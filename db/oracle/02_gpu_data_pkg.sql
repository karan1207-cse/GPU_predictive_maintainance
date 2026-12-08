-- =====================================================================
-- 02_gpu_data_pkg.sql  -  PL/SQL package: validate, load, summarise,
-- reconcile. Run as GPU_APP.
-- =====================================================================

-- ---------- Spec: the "menu" other code can call ----------
CREATE OR REPLACE PACKAGE gpu_data_pkg AS
  -- Same rule as app/model.py: >= 0.5 HIGH, >= 0.2 MEDIUM, else LOW.
  FUNCTION expected_risk (p_prob NUMBER) RETURN VARCHAR2 DETERMINISTIC;

  -- Check every staging row of a batch; load good rows into PREDICTIONS,
  -- write bad rows to LOAD_ERRORS. Returns nothing; see the tables.
  PROCEDURE load_from_staging (p_batch_id VARCHAR2);

  -- Rebuild DAILY_NODE_RISK for the last p_days days (safe to re-run).
  PROCEDURE build_daily_summary (p_days NUMBER DEFAULT 1);

  -- Compare staging with what was loaded and store PASS/FAIL checks
  -- in MIGRATION_RECON.
  PROCEDURE reconcile (p_batch_id VARCHAR2);
END gpu_data_pkg;
/

-- ---------- Body: the "kitchen" where the work happens ----------
CREATE OR REPLACE PACKAGE BODY gpu_data_pkg AS

  FUNCTION expected_risk (p_prob NUMBER) RETURN VARCHAR2 DETERMINISTIC IS
  BEGIN
    IF p_prob >= 0.5 THEN
      RETURN 'HIGH';
    ELSIF p_prob >= 0.2 THEN
      RETURN 'MEDIUM';
    ELSE
      RETURN 'LOW';
    END IF;
  END expected_risk;

  -- Private helper: write one rejected row to the reject tray.
  -- AUTONOMOUS_TRANSACTION means the error is saved even if the main
  -- load is later rolled back.
  PROCEDURE log_error (p_batch_id VARCHAR2, p_stg_row_id NUMBER,
                       p_prediction_id VARCHAR2, p_reason VARCHAR2) IS
    PRAGMA AUTONOMOUS_TRANSACTION;
  BEGIN
    INSERT INTO load_errors (batch_id, stg_row_id, prediction_id, reason)
    VALUES (p_batch_id, p_stg_row_id, p_prediction_id, SUBSTR(p_reason, 1, 400));
    COMMIT;
  END log_error;

  PROCEDURE load_from_staging (p_batch_id VARCHAR2) IS
    v_reason VARCHAR2(400);
  BEGIN
    FOR r IN (SELECT * FROM stg_predictions
              WHERE batch_id = p_batch_id
              ORDER BY stg_row_id) LOOP
      v_reason := NULL;

      -- Rule checks: stop at the first problem found for this row.
      IF r.prediction_id IS NULL THEN
        v_reason := 'Missing prediction_id';
      ELSIF LENGTH(r.prediction_id) > 36 THEN
        v_reason := 'prediction_id longer than 36 characters';
      ELSIF r.gpu_id IS NULL AND r.hostname IS NULL THEN
        v_reason := 'Neither gpu_id nor hostname given';
      ELSIF r.failure_probability IS NULL
         OR r.failure_probability NOT BETWEEN 0 AND 1 THEN
        v_reason := 'Probability missing or outside 0-1';
      ELSIF r.risk_level IS NULL
         OR UPPER(TRIM(r.risk_level)) != expected_risk(r.failure_probability) THEN
        v_reason := 'Risk level ' || NVL(r.risk_level, 'NULL')
                    || ' does not match probability (expected '
                    || expected_risk(r.failure_probability) || ')';
      END IF;

      IF v_reason IS NOT NULL THEN
        log_error(p_batch_id, r.stg_row_id, r.prediction_id, v_reason);
      ELSE
        BEGIN
          INSERT INTO predictions (
            prediction_id, timestamp, gpu_id, hostname, serial,
            failure_probability, risk_level, model_name, model_version,
            features_json, acknowledged, created_at, load_batch_id)
          VALUES (
            r.prediction_id, NVL(r.timestamp, SYSTIMESTAMP), r.gpu_id,
            r.hostname, r.serial, r.failure_probability,
            UPPER(TRIM(r.risk_level)),
            NVL(r.model_name, 'GPU_Failure_XGBoost'),
            NVL(r.model_version, '1'), r.features_json,
            CASE WHEN NVL(r.acknowledged, 0) = 0 THEN 0 ELSE 1 END,
            NVL(r.created_at, SYSTIMESTAMP), p_batch_id);
        EXCEPTION
          WHEN DUP_VAL_ON_INDEX THEN
            log_error(p_batch_id, r.stg_row_id, r.prediction_id,
                      'Duplicate prediction_id');
          WHEN OTHERS THEN
            log_error(p_batch_id, r.stg_row_id, r.prediction_id, SQLERRM);
        END;
      END IF;
    END LOOP;
    COMMIT;
  END load_from_staging;

  PROCEDURE build_daily_summary (p_days NUMBER DEFAULT 1) IS
  BEGIN
    MERGE INTO daily_node_risk d
    USING (
      SELECT hostname,
             TRUNC(CAST(timestamp AS DATE))                         AS day,
             COUNT(*)                                               AS n_predictions,
             AVG(failure_probability)                               AS avg_prob,
             MAX(failure_probability)                               AS max_prob,
             SUM(CASE WHEN risk_level = 'HIGH' THEN 1 ELSE 0 END)   AS n_high
      FROM   predictions
      WHERE  hostname IS NOT NULL
      AND    timestamp >= TRUNC(SYSDATE) - p_days
      GROUP  BY hostname, TRUNC(CAST(timestamp AS DATE))
    ) s
    ON (d.hostname = s.hostname AND d.day = s.day)
    WHEN MATCHED THEN UPDATE SET
      d.n_predictions = s.n_predictions,
      d.avg_prob      = s.avg_prob,
      d.max_prob      = s.max_prob,
      d.n_high        = s.n_high,
      d.refreshed_at  = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
      (hostname, day, n_predictions, avg_prob, max_prob, n_high)
      VALUES (s.hostname, s.day, s.n_predictions, s.avg_prob, s.max_prob, s.n_high);
    COMMIT;
  END build_daily_summary;

  -- Private helper: store one check result.
  PROCEDURE save_check (p_batch_id VARCHAR2, p_name VARCHAR2,
                        p_source NUMBER, p_target NUMBER) IS
  BEGIN
    MERGE INTO migration_recon m
    USING (SELECT p_batch_id AS batch_id, p_name AS check_name FROM dual) s
    ON (m.batch_id = s.batch_id AND m.check_name = s.check_name)
    WHEN MATCHED THEN UPDATE SET
      m.source_value = p_source, m.target_value = p_target,
      m.status = CASE WHEN ROUND(p_source, 6) = ROUND(p_target, 6)
                      THEN 'PASS' ELSE 'FAIL' END,
      m.checked_at = SYSTIMESTAMP
    WHEN NOT MATCHED THEN INSERT
      (batch_id, check_name, source_value, target_value, status)
      VALUES (p_batch_id, p_name, p_source, p_target,
              CASE WHEN ROUND(p_source, 6) = ROUND(p_target, 6)
                   THEN 'PASS' ELSE 'FAIL' END);
  END save_check;

  PROCEDURE reconcile (p_batch_id VARCHAR2) IS
    v_staged   NUMBER;
    v_loaded   NUMBER;
    v_rejected NUMBER;
    v_src_sum  NUMBER;
    v_tgt_sum  NUMBER;
    v_high     NUMBER;
    v_alerts   NUMBER;
    v_missing  NUMBER;
  BEGIN
    -- 1. Every staged row is either loaded or rejected.
    SELECT COUNT(*) INTO v_staged FROM stg_predictions WHERE batch_id = p_batch_id;
    SELECT COUNT(*) INTO v_loaded FROM predictions     WHERE load_batch_id = p_batch_id;
    SELECT COUNT(DISTINCT stg_row_id) INTO v_rejected
    FROM   load_errors WHERE batch_id = p_batch_id;
    save_check(p_batch_id, 'ROW_COUNT (staged = loaded + rejected)',
               v_staged, v_loaded + v_rejected);

    -- 2. Values did not change on the way: probability totals match.
    SELECT NVL(SUM(s.failure_probability), 0) INTO v_src_sum
    FROM   stg_predictions s
    WHERE  s.batch_id = p_batch_id
    AND    s.stg_row_id NOT IN (SELECT e.stg_row_id FROM load_errors e
                                WHERE e.batch_id = p_batch_id
                                AND   e.stg_row_id IS NOT NULL);
    SELECT NVL(SUM(failure_probability), 0) INTO v_tgt_sum
    FROM   predictions WHERE load_batch_id = p_batch_id;
    save_check(p_batch_id, 'PROBABILITY_SUM (valid staged = loaded)', v_src_sum, v_tgt_sum);

    -- 3. The trigger created one alert per HIGH-risk row.
    SELECT COUNT(*) INTO v_high
    FROM   predictions WHERE load_batch_id = p_batch_id AND risk_level = 'HIGH';
    SELECT COUNT(*) INTO v_alerts
    FROM   gpu_alerts a JOIN predictions p ON p.prediction_id = a.prediction_id
    WHERE  p.load_batch_id = p_batch_id;
    save_check(p_batch_id, 'HIGH_ALERTS (high rows = alerts)', v_high, v_alerts);

    -- 4. No row went missing: staged IDs MINUS loaded MINUS rejected = 0.
    SELECT COUNT(*) INTO v_missing FROM (
      SELECT stg_row_id FROM stg_predictions WHERE batch_id = p_batch_id
      MINUS
      SELECT s.stg_row_id FROM stg_predictions s
      JOIN   predictions p ON p.prediction_id = s.prediction_id
                          AND p.load_batch_id = s.batch_id
      WHERE  s.batch_id = p_batch_id
      MINUS
      SELECT stg_row_id FROM load_errors WHERE batch_id = p_batch_id
    );
    save_check(p_batch_id, 'MISSING_ROWS (should be 0)', 0, v_missing);

    COMMIT;
  END reconcile;

END gpu_data_pkg;
/

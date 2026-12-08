-- =====================================================================
-- 03_trigger_views_job.sql  -  Automatic alert trigger, dashboard
-- views and the nightly scheduler job. Run as GPU_APP.
-- =====================================================================

-- Trigger: every HIGH-risk prediction gets an alert, whether it came
-- from the API or from a migration.
CREATE OR REPLACE TRIGGER trg_high_risk_alert
AFTER INSERT ON predictions
FOR EACH ROW
WHEN (NEW.risk_level = 'HIGH')
BEGIN
  INSERT INTO gpu_alerts (prediction_id, gpu_id, hostname, failure_probability)
  VALUES (:NEW.prediction_id, :NEW.gpu_id, :NEW.hostname, :NEW.failure_probability);
END;
/

-- View: the latest prediction for every GPU (window function ROW_NUMBER).
CREATE OR REPLACE VIEW v_fleet_latest_risk AS
SELECT prediction_id, timestamp, gpu_id, hostname, serial,
       failure_probability, risk_level, acknowledged
FROM (
  SELECT p.*,
         ROW_NUMBER() OVER (PARTITION BY gpu_id ORDER BY timestamp DESC) AS rn
  FROM   predictions p
  WHERE  gpu_id IS NOT NULL
)
WHERE rn = 1;

-- View: is each node getting better or worse day by day? (window function LAG)
CREATE OR REPLACE VIEW v_node_risk_trend AS
SELECT hostname, day, n_predictions, avg_prob, max_prob, n_high,
       avg_prob - LAG(avg_prob) OVER (PARTITION BY hostname ORDER BY day)
         AS change_vs_prev_day
FROM   daily_node_risk;

-- View: open (unacknowledged) alerts, newest first.
CREATE OR REPLACE VIEW v_open_alerts AS
SELECT a.alert_id, a.created_at, a.gpu_id, a.hostname, a.failure_probability
FROM   gpu_alerts a
JOIN   predictions p ON p.prediction_id = a.prediction_id
WHERE  p.acknowledged = 0;

-- Scheduler job: rebuild yesterday's and today's summary every night at 01:00.
BEGIN
  DBMS_SCHEDULER.CREATE_JOB(
    job_name        => 'JOB_DAILY_NODE_RISK',
    job_type        => 'PLSQL_BLOCK',
    job_action      => 'BEGIN gpu_data_pkg.build_daily_summary(1); END;',
    start_date      => SYSTIMESTAMP,
    repeat_interval => 'FREQ=DAILY;BYHOUR=1;BYMINUTE=0;BYSECOND=0',
    enabled         => TRUE,
    comments        => 'Nightly per-node GPU risk summary');
END;
/

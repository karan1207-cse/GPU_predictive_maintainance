-- =====================================================================
-- 01_schema.sql  -  Tables for the GPU predictive-maintenance app
-- Run as the application user (GPU_APP) in the FREEPDB1 database.
-- =====================================================================

-- Main table: one row per prediction. Same columns the FastAPI app
-- (app/database.py) reads and writes, plus constraints that keep
-- bad data out even if the app has a bug.
CREATE TABLE predictions (
  prediction_id       VARCHAR2(36)   PRIMARY KEY,
  timestamp           TIMESTAMP      DEFAULT SYSTIMESTAMP,
  gpu_id              VARCHAR2(64),
  hostname            VARCHAR2(128),
  serial              VARCHAR2(64),
  failure_probability NUMBER         NOT NULL
        CONSTRAINT chk_pred_prob CHECK (failure_probability BETWEEN 0 AND 1),
  risk_level          VARCHAR2(10)   NOT NULL
        CONSTRAINT chk_pred_risk CHECK (risk_level IN ('HIGH','MEDIUM','LOW')),
  model_name          VARCHAR2(64)   DEFAULT 'GPU_Failure_XGBoost',
  model_version       VARCHAR2(16)   DEFAULT '1',
  features_json       CLOB,
  acknowledged        NUMBER(1)      DEFAULT 0 NOT NULL
        CONSTRAINT chk_pred_ack CHECK (acknowledged IN (0,1)),
  created_at          TIMESTAMP      DEFAULT SYSTIMESTAMP,
  load_batch_id       VARCHAR2(40)   -- which migration batch loaded the row (NULL = written by the app)
);
CREATE INDEX ix_predictions_gpu_id   ON predictions (gpu_id);
CREATE INDEX ix_predictions_hostname ON predictions (hostname);
CREATE INDEX ix_predictions_ts       ON predictions (timestamp);

-- Staging ("waiting room"): raw rows land here first, with no rules,
-- so nothing is lost before it has been checked.
CREATE TABLE stg_predictions (
  stg_row_id          NUMBER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  batch_id            VARCHAR2(40)   NOT NULL,
  prediction_id       VARCHAR2(200),
  timestamp           TIMESTAMP,
  gpu_id              VARCHAR2(200),
  hostname            VARCHAR2(200),
  serial              VARCHAR2(200),
  failure_probability NUMBER,
  risk_level          VARCHAR2(50),
  model_name          VARCHAR2(200),
  model_version       VARCHAR2(50),
  features_json       CLOB,
  acknowledged        NUMBER,
  created_at          TIMESTAMP,
  staged_at           TIMESTAMP      DEFAULT SYSTIMESTAMP
);
CREATE INDEX ix_stg_batch ON stg_predictions (batch_id);

-- Reject tray: every row that fails a check, with the reason.
CREATE TABLE load_errors (
  error_id       NUMBER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  batch_id       VARCHAR2(40),
  stg_row_id     NUMBER,          -- which staging row was rejected
  prediction_id  VARCHAR2(200),
  reason         VARCHAR2(400),
  logged_at      TIMESTAMP DEFAULT SYSTIMESTAMP
);

-- Alerts: filled automatically by trigger TRG_HIGH_RISK_ALERT.
CREATE TABLE gpu_alerts (
  alert_id            NUMBER GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  prediction_id       VARCHAR2(36) NOT NULL
        REFERENCES predictions (prediction_id) ON DELETE CASCADE,
  gpu_id              VARCHAR2(64),
  hostname            VARCHAR2(128),
  failure_probability NUMBER,
  created_at          TIMESTAMP DEFAULT SYSTIMESTAMP
);

-- Nightly summary: one row per node (hostname) per day.
CREATE TABLE daily_node_risk (
  hostname       VARCHAR2(128) NOT NULL,
  day            DATE          NOT NULL,
  n_predictions  NUMBER,
  avg_prob       NUMBER,
  max_prob       NUMBER,
  n_high         NUMBER,
  refreshed_at   TIMESTAMP DEFAULT SYSTIMESTAMP,
  CONSTRAINT pk_daily_node_risk PRIMARY KEY (hostname, day)
);

-- Reconciliation report for each migration batch.
CREATE TABLE migration_recon (
  batch_id      VARCHAR2(40)  NOT NULL,
  check_name    VARCHAR2(60)  NOT NULL,
  source_value  NUMBER,
  target_value  NUMBER,
  status        VARCHAR2(4)   CHECK (status IN ('PASS','FAIL')),
  checked_at    TIMESTAMP DEFAULT SYSTIMESTAMP,
  CONSTRAINT pk_migration_recon PRIMARY KEY (batch_id, check_name)
);

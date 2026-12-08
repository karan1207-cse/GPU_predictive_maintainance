
# GPU Health & Failure Detection Platform

A machine learning-based platform designed to analyse GPU telemetry, detect unusual operating behaviour, and predict potential GPU failures.

## Project Overview

GPU infrastructure generates large amounts of telemetry data. Analysing this data can help identify abnormal hardware behaviour and potential failures.

This project uses machine learning techniques to detect anomalies and predict GPU failures using historical telemetry data.

### Key Features

- GPU telemetry data analysis
- Anomaly detection using Isolation Forest
- Failure prediction using XGBoost
- Model performance evaluation
- Model explainability using SHAP
- Experiment tracking using MLflow
- GPU health monitoring concepts

## Dataset Information

The dataset contains approximately:

| Description | Value |
|---|---:|
| Total Records | 50,259 |
| Total Columns | 150 |
| Training Records | 40,207 |
| Testing Records | 10,052 |
| Training Failures | 241 |
| Testing Failures | 54 |

The dataset contains highly imbalanced failure records, making precision and recall important evaluation metrics.

## Technology Stack

- Python
- Pandas
- NumPy
- Scikit-learn
- XGBoost
- LightGBM
- Isolation Forest
- SHAP
- MLflow
- FastAPI
- React

## Machine Learning Models

### 1. Isolation Forest

Isolation Forest is an unsupervised machine learning algorithm used for anomaly detection.

It identifies unusual observations by randomly selecting features and splitting data. Anomalies generally require fewer splits to become isolated.

In this project, it is used to identify unusual GPU telemetry patterns.

### 2. XGBoost

XGBoost is a supervised machine learning algorithm based on gradient-boosted decision trees.

It learns from labelled historical telemetry data to predict potential GPU failures.

### 3. SHAP Explainability

SHAP helps explain machine learning predictions by showing how individual features contribute to model outputs.

It helps understand which telemetry features influence failure predictions.

## Model Performance

Recorded experimental results:

| Model | Metric | Score |
|---|---|---:|
| XGBoost | ROC-AUC | 0.8665 |
| XGBoost | PR-AUC | 0.3211 |
| LightGBM | ROC-AUC | 0.8450 |

### Evaluation Metrics

- **ROC-AUC:** Measures how well the model distinguishes positive and negative classes.
- **PR-AUC:** Measures the precision-recall trade-off, especially useful for imbalanced datasets.
- **Precision:** Percentage of predicted failures that are actual failures.
- **Recall:** Percentage of actual failures correctly identified.

## Project Workflow

1. Collect GPU telemetry data.
2. Inspect and preprocess the dataset.
3. Prepare features for machine learning.
4. Split the dataset into training and testing sets.
5. Apply Isolation Forest for anomaly detection.
6. Train XGBoost for failure prediction.
7. Evaluate models using ROC-AUC and PR-AUC.
8. Track experiments using MLflow.
9. Analyse feature contributions using SHAP.

## Oracle Database Backend (PL/SQL)

The prediction store runs on **Oracle Database 23ai Free** (SQLite is still the fallback when `DATABASE_URL` is not set).

| Piece | File | What it does |
|---|---|---|
| Tables + constraints | `db/oracle/01_schema.sql` | `PREDICTIONS` (probability must be 0-1, risk must be HIGH/MEDIUM/LOW), staging, error log, alerts, daily summary, reconciliation report |
| PL/SQL package | `db/oracle/02_gpu_data_pkg.sql` | `GPU_DATA_PKG`: row-by-row validation from staging with error logging, `MERGE`-based daily summary, migration reconciliation |
| Trigger, views, job | `db/oracle/03_trigger_views_job.sql` | `TRG_HIGH_RISK_ALERT` creates an alert for every HIGH-risk prediction; window-function views (`ROW_NUMBER`, `LAG`); `DBMS_SCHEDULER` job at 01:00 every night |
| Setup | `scripts/oracle_setup.py` | Runs the SQL files and checks for PL/SQL compile errors (`--reset` rebuilds) |
| Migration | `scripts/migrate_sqlite_to_oracle.py` | SQLite -> staging -> validate/load -> PASS/FAIL reconciliation report |

**Run it locally**

```bash
docker run -d --name gpu-oracle -p 1521:1521 -e ORACLE_PASSWORD=<sys-password>   -e APP_USER=gpu_app -e APP_USER_PASSWORD=<app-password>   -v gpu-oracle-data:/opt/oracle/oradata gvenzl/oracle-free:23-slim
# .env: ORACLE_DSN=localhost:1521/FREEPDB1, ORACLE_SYS_PASSWORD, ORACLE_APP_PASSWORD,
#       DATABASE_URL=oracle+oracledb://gpu_app:<app-password>@localhost:1521/?service_name=FREEPDB1
python scripts/oracle_setup.py
python scripts/migrate_sqlite_to_oracle.py --inject-bad-rows
uvicorn app.main:app --reload
```

**Migration result** (500 historical predictions + 4 deliberately broken rows): 500 loaded, 4 rejected with reasons (missing ID, probability 1.7, risk label contradicting probability, duplicate ID); all four reconciliation checks PASS (row count 504 = 500 + 4, probability sum 11.2974 = 11.2974, HIGH rows 2 = alerts 2, missing rows 0).

## Why This Project?

GPU failures can affect infrastructure availability and performance.

Predictive maintenance helps identify unusual operating conditions and potential hardware risks before they become critical problems.

This project explores how machine learning can support proactive GPU health monitoring.

## Future Improvements

- Improve failure prediction performance.
- Evaluate time-based and GPU-based train/test splitting.
- Implement real-time telemetry monitoring.
- Add data drift detection.
- Improve model explainability.
- Develop automated model retraining workflows.

## Author

**Karan Almad**

Computer Science Engineering Student

Interested in Machine Learning, Software Development and Cloud Technologies.

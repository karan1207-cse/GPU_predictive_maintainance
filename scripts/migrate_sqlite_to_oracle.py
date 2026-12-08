"""
migrate_sqlite_to_oracle.py - Move prediction history from the old SQLite
file (predictions.db) into Oracle, then prove nothing was lost.

Steps (the standard data-migration pattern):
  1. Extract   - read every row from SQLite, exactly as it is.
  2. Land      - insert the rows into STG_PREDICTIONS with a new batch id.
  3. Load      - call gpu_data_pkg.load_from_staging: good rows go to
                 PREDICTIONS, bad rows go to LOAD_ERRORS with a reason.
  4. Reconcile - call gpu_data_pkg.reconcile and print the PASS/FAIL report.

Usage:
  python scripts/migrate_sqlite_to_oracle.py [--sqlite predictions.db]
         [--inject-bad-rows]   # add a few broken rows to show the reject tray working
"""
import argparse
import os
import sqlite3
import sys
from datetime import datetime
from pathlib import Path

import oracledb

sys.path.insert(0, str(Path(__file__).resolve().parent))
from oracle_setup import ROOT, load_env  # noqa: E402

COLUMNS = [
    "prediction_id", "timestamp", "gpu_id", "hostname", "serial",
    "failure_probability", "risk_level", "model_name", "model_version",
    "features_json", "acknowledged", "created_at",
]


def parse_ts(value):
    """SQLite stores datetimes as text; turn them back into datetime objects."""
    if value is None or isinstance(value, datetime):
        return value
    text = str(value).replace("T", " ")
    for fmt in ("%Y-%m-%d %H:%M:%S.%f", "%Y-%m-%d %H:%M:%S"):
        try:
            return datetime.strptime(text[:26], fmt)
        except ValueError:
            continue
    return None


def extract(sqlite_path: Path) -> list[tuple]:
    with sqlite3.connect(sqlite_path) as src:
        rows = src.execute(f"SELECT {', '.join(COLUMNS)} FROM predictions").fetchall()
    out = []
    for r in rows:
        r = list(r)
        r[1] = parse_ts(r[1])    # timestamp
        r[11] = parse_ts(r[11])  # created_at
        out.append(tuple(r))
    return out


def bad_rows(sample: tuple) -> list[tuple]:
    """Deliberately broken copies of a real row, to show validation working."""
    def variant(**changes):
        row = dict(zip(COLUMNS, sample))
        row.update(changes)
        return tuple(row[c] for c in COLUMNS)

    return [
        variant(prediction_id=None),                                   # missing key
        variant(prediction_id="bad-prob-0001", failure_probability=1.7),  # impossible value
        variant(prediction_id="bad-risk-0001", failure_probability=0.9,
                risk_level="LOW"),                                     # label contradicts value
        variant(prediction_id=sample[0]),                              # duplicate of a real row
    ]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--sqlite", default=str(ROOT / "predictions.db"))
    parser.add_argument("--inject-bad-rows", action="store_true")
    args = parser.parse_args()

    load_env()
    rows = extract(Path(args.sqlite))
    print(f"1. Extract   : {len(rows)} rows read from {Path(args.sqlite).name}")
    if args.inject_bad_rows and rows:
        rows += bad_rows(rows[0])
        print(f"              + 4 deliberately broken rows (test of the reject tray)")

    batch_id = "MIG-" + datetime.now().strftime("%Y%m%d-%H%M%S")
    with oracledb.connect(
        user=os.environ.get("ORACLE_APP_USER", "gpu_app"),
        password=os.environ["ORACLE_APP_PASSWORD"],
        dsn=os.environ["ORACLE_DSN"],
    ) as conn:
        cur = conn.cursor()
        cur.setinputsizes(features_json=oracledb.DB_TYPE_CLOB)
        cur.executemany(
            f"INSERT INTO stg_predictions (batch_id, {', '.join(COLUMNS)}) "
            f"VALUES (:batch_id, {', '.join(':' + c for c in COLUMNS)})",
            [dict(zip(COLUMNS, r), batch_id=batch_id) for r in rows],
        )
        conn.commit()
        print(f"2. Land      : {len(rows)} rows in STG_PREDICTIONS, batch {batch_id}")

        cur.callproc("gpu_data_pkg.load_from_staging", [batch_id])
        cur.execute("SELECT COUNT(*) FROM predictions WHERE load_batch_id = :b", b=batch_id)
        loaded = cur.fetchone()[0]
        cur.execute("SELECT prediction_id, reason FROM load_errors WHERE batch_id = :b ORDER BY error_id", b=batch_id)
        errors = cur.fetchall()
        print(f"3. Load      : {loaded} loaded, {len(errors)} rejected")
        for pid, reason in errors:
            print(f"              rejected {pid or '(no id)'}: {reason}")

        cur.callproc("gpu_data_pkg.reconcile", [batch_id])
        cur.execute(
            "SELECT check_name, source_value, target_value, status FROM migration_recon "
            "WHERE batch_id = :b ORDER BY check_name", b=batch_id)
        print("4. Reconcile :")
        all_pass = True
        for name, src, tgt, status in cur.fetchall():
            all_pass &= status == "PASS"
            print(f"              {status}  {name}: source={src:g} target={tgt:g}")
        print("Migration " + ("PASSED all checks." if all_pass else "FAILED a check - see above."))
        if not all_pass:
            raise SystemExit(1)


if __name__ == "__main__":
    main()

"""
oracle_setup.py - Create (or re-create) the Oracle schema for the GPU app.

Runs, in order:
  00_grants.sql             as SYSTEM  (privileges for GPU_APP)
  99_drop_all.sql           as GPU_APP (only with --reset)
  01_schema.sql             as GPU_APP (tables)
  02_gpu_data_pkg.sql       as GPU_APP (PL/SQL package)
  03_trigger_views_job.sql  as GPU_APP (trigger, views, scheduler job)

Connection details come from the project's .env file:
  ORACLE_DSN, ORACLE_SYS_PASSWORD, ORACLE_APP_USER, ORACLE_APP_PASSWORD

Usage:
  python scripts/oracle_setup.py            # first-time setup
  python scripts/oracle_setup.py --reset    # drop everything and rebuild
"""
import argparse
import os
import re
from pathlib import Path

import oracledb

ROOT = Path(__file__).resolve().parents[1]
SQL_DIR = ROOT / "db" / "oracle"


def load_env(path: Path = ROOT / ".env") -> None:
    """Read KEY=VALUE lines from .env into os.environ (no extra package needed)."""
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            os.environ.setdefault(key.strip(), value.strip())


def split_sql(script: str) -> list[str]:
    """
    Split a SQL*Plus-style script into statements.
    - PL/SQL blocks (CREATE PACKAGE/TRIGGER/PROCEDURE, BEGIN...END) end with a line containing only "/".
    - Plain SQL statements end with ";".
    """
    statements, buf, in_plsql = [], [], False
    for raw in script.splitlines():
        line = raw.rstrip()
        stripped = line.strip()
        if not buf and (not stripped or stripped.startswith("--")):
            continue
        if not buf and re.match(
            r"(?i)^(create\s+(or\s+replace\s+)?(package|trigger|procedure|function)|begin|declare)\b",
            stripped,
        ):
            in_plsql = True
        if in_plsql:
            if stripped == "/":
                statements.append("\n".join(buf).strip())
                buf, in_plsql = [], False
            else:
                buf.append(line)
        else:
            buf.append(line)
            if stripped.endswith(";"):
                statements.append("\n".join(buf).strip().rstrip(";"))
                buf = []
    if buf and "".join(buf).strip():
        statements.append("\n".join(buf).strip().rstrip(";"))
    return statements


def run_file(conn, name: str) -> None:
    cur = conn.cursor()
    for stmt in split_sql((SQL_DIR / name).read_text(encoding="utf-8")):
        cur.execute(stmt)
    conn.commit()
    print(f"  ok  {name}")


def check_compile_errors(conn) -> None:
    cur = conn.cursor()
    cur.execute("SELECT name, type, line, text FROM user_errors ORDER BY name, sequence")
    errors = cur.fetchall()
    if errors:
        for name, typ, line, text in errors:
            print(f"  COMPILE ERROR {typ} {name} line {line}: {text}")
        raise SystemExit(1)
    print("  ok  no PL/SQL compile errors")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--reset", action="store_true", help="drop all objects first")
    args = parser.parse_args()

    load_env()
    dsn = os.environ["ORACLE_DSN"]
    app_user = os.environ.get("ORACLE_APP_USER", "gpu_app")

    print("As SYSTEM:")
    with oracledb.connect(user="system", password=os.environ["ORACLE_SYS_PASSWORD"], dsn=dsn) as sys_conn:
        run_file(sys_conn, "00_grants.sql")

    print(f"As {app_user.upper()}:")
    with oracledb.connect(user=app_user, password=os.environ["ORACLE_APP_PASSWORD"], dsn=dsn) as conn:
        if args.reset:
            run_file(conn, "99_drop_all.sql")
        for name in ("01_schema.sql", "02_gpu_data_pkg.sql", "03_trigger_views_job.sql"):
            run_file(conn, name)
        check_compile_errors(conn)
    print("Oracle schema is ready.")


if __name__ == "__main__":
    main()

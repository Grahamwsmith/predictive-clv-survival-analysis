"""
=============================================================================
 execute_pipeline.py — Run the SQL CTE Pipeline Against PostgreSQL
=============================================================================
 Executes the Phase 1 SQL files in order:
   1. 01_rfm_pipeline.sql → Creates mv_rfm_matrix materialized view
   2. 02_validation_queries.sql → Runs data quality audits (optional)

 Usage:
   python scripts/execute_pipeline.py \
       --host localhost --port 5432 \
       --db customer_clv --user postgres --password YOUR_PASSWORD

   # Include validation queries:
   python scripts/execute_pipeline.py \
       --host localhost --port 5432 \
       --db customer_clv --user postgres --password YOUR_PASSWORD \
       --validate
=============================================================================
"""

import argparse
import os
import sys

import psycopg2
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT


def execute_sql_file(cursor, filepath: str, label: str) -> None:
    """Read and execute a SQL file, printing progress."""
    if not os.path.exists(filepath):
        print(f"  ERROR: File not found: {filepath}")
        sys.exit(1)

    print(f"\n{'='*60}")
    print(f"  Executing: {label}")
    print(f"  File:      {filepath}")
    print(f"{'='*60}")

    with open(filepath, "r", encoding="utf-8") as f:
        sql = f.read()

    # Split on semicolons to execute statements individually.
    # This allows us to see results from SELECT statements in the
    # validation script.
    statements = [s.strip() for s in sql.split(";") if s.strip()]

    for i, stmt in enumerate(statements, 1):
        # Skip empty or comment-only statements
        lines = [l for l in stmt.split("\n") if l.strip() and not l.strip().startswith("--")]
        if not lines:
            continue

        # Determine statement type for logging
        first_word = lines[0].strip().split()[0].upper() if lines else ""
        print(f"\n  [{i}/{len(statements)}] {first_word}...", end=" ")

        try:
            cursor.execute(stmt)

            # If it's a SELECT, fetch and display results
            if first_word == "SELECT":
                if cursor.description:
                    col_names = [desc[0] for desc in cursor.description]
                    rows = cursor.fetchall()
                    print(f"({len(rows)} rows)")

                    # Print as formatted table
                    if rows:
                        # Calculate column widths
                        widths = [len(str(c)) for c in col_names]
                        for row in rows:
                            for j, val in enumerate(row):
                                widths[j] = max(widths[j], len(str(val)))

                        # Header
                        header = " | ".join(
                            str(c).ljust(widths[j]) for j, c in enumerate(col_names)
                        )
                        print(f"    {header}")
                        print(f"    {'-+-'.join('-' * w for w in widths)}")

                        # Rows (limit to 20 for readability)
                        for row in rows[:20]:
                            line = " | ".join(
                                str(v).ljust(widths[j]) for j, v in enumerate(row)
                            )
                            print(f"    {line}")
                        if len(rows) > 20:
                            print(f"    ... ({len(rows) - 20} more rows)")
            else:
                print("OK")

        except psycopg2.Error as e:
            print(f"ERROR")
            print(f"    {e.pgerror or e}")
            # Don't exit on SELECT errors in validation, they're informational
            if first_word not in ("SELECT",):
                raise


def main():
    parser = argparse.ArgumentParser(
        description="Execute Phase 1 SQL pipeline against PostgreSQL"
    )
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--port", type=int, default=5432)
    parser.add_argument("--db", default="customer_clv")
    parser.add_argument("--user", default="postgres")
    parser.add_argument("--password", required=True)
    parser.add_argument(
        "--validate", action="store_true",
        help="Also run the validation queries after creating the pipeline"
    )

    args = parser.parse_args()

    # Resolve SQL file paths relative to this script's directory
    script_dir = os.path.dirname(os.path.abspath(__file__))
    project_root = os.path.dirname(script_dir)
    pipeline_sql = os.path.join(project_root, "sql", "01_rfm_pipeline.sql")
    validation_sql = os.path.join(project_root, "sql", "02_validation_queries.sql")

    # Connect
    print(f"\nConnecting to PostgreSQL: {args.user}@{args.host}:{args.port}/{args.db}")
    conn = psycopg2.connect(
        host=args.host,
        port=args.port,
        dbname=args.db,
        user=args.user,
        password=args.password,
    )
    conn.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
    cursor = conn.cursor()

    print("Connected. OK")

    try:
        # Execute the RFM pipeline
        execute_sql_file(cursor, pipeline_sql, "Phase 1: RFM Pipeline")

        # Optionally run validation
        if args.validate:
            execute_sql_file(cursor, validation_sql, "Phase 1: Validation Queries")
        else:
            print("\n  Skipping validation queries. Use --validate to include them.")

    finally:
        cursor.close()
        conn.close()
        print("\nConnection closed. Pipeline execution complete.\n")


if __name__ == "__main__":
    main()

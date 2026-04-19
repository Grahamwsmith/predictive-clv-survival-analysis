"""
=============================================================================
 load_dataset.py — CSV → PostgreSQL Data Loader
=============================================================================
 Reads the raw DataCo Supply Chain CSV, cleanses column names to
 snake_case, and loads into a PostgreSQL staging table. Dates are stored
 as TEXT intentionally so the SQL CTE pipeline can demonstrate explicit
 TO_TIMESTAMP → DATE casting.

 Usage:
   python scripts/load_dataset.py \
       --csv  "path/to/DataCoSupplyChainDataset.csv" \
       --host localhost --port 5432 \
       --db   customer_clv \
       --user postgres --password YOUR_PASSWORD

 The script will:
   1. Read the CSV (handles ISO-8859-1 / latin-1 encoding).
   2. Normalize all column headers to PostgreSQL-safe snake_case.
   3. Force date columns to remain as TEXT for downstream SQL casting.
   4. Create (or replace) the 'supply_chain_raw' table.
   5. Print row counts and column inventory for verification.
=============================================================================
"""

import argparse
import re
import sys
import time

import pandas as pd
from sqlalchemy import create_engine, text


# ---------------------------------------------------------------------------
# Column name normalizer
# ---------------------------------------------------------------------------
def normalize_column_name(col: str) -> str:
    """
    Convert a messy CSV header to a PostgreSQL-safe snake_case identifier.

    Examples:
        'order date (DateOrders)' → 'order_date_dateorders'
        'Customer Id'             → 'customer_id'
        'Late_delivery_risk'      → 'late_delivery_risk'
        'Days for shipping (real)'→ 'days_for_shipping_real'
    """
    col = col.strip().lower()
    col = col.replace("(", "_").replace(")", "")
    col = col.replace(" ", "_").replace("-", "_")
    col = re.sub(r"_+", "_", col)   # collapse multiple underscores
    col = col.strip("_")
    return col


# Targeted overrides: cleaner names for columns used heavily in the pipeline
RENAME_OVERRIDES = {
    "order_date_dateorders": "order_date_raw",
    "shipping_date_dateorders": "shipping_date_raw",
}


def clean_columns(df: pd.DataFrame) -> pd.DataFrame:
    """Apply normalize + overrides to all DataFrame columns."""
    df.columns = [normalize_column_name(c) for c in df.columns]
    df.rename(columns=RENAME_OVERRIDES, inplace=True)
    return df


# ---------------------------------------------------------------------------
# Main loader
# ---------------------------------------------------------------------------
def load_csv_to_postgres(
    csv_path: str,
    host: str,
    port: int,
    db: str,
    user: str,
    password: str,
    table_name: str = "supply_chain_raw",
) -> None:
    """Read, clean, and load the DataCo CSV into PostgreSQL."""

    # ---- 1. Read CSV ----
    print(f"\n[1/5] Reading CSV: {csv_path}")
    start = time.time()
    df = pd.read_csv(
        csv_path,
        encoding="latin-1",        # DataCo dataset uses ISO-8859-1
        low_memory=False,           # avoid mixed-type inference warnings
    )
    elapsed = time.time() - start
    print(f"      Loaded {len(df):,} rows × {len(df.columns)} columns in {elapsed:.1f}s")

    # ---- 2. Normalize column names ----
    print("[2/5] Normalizing column names to snake_case...")
    df = clean_columns(df)

    # Print column inventory (useful for auditing)
    print("      Column inventory:")
    for i, col in enumerate(df.columns, 1):
        print(f"        {i:>2}. {col}  ({df[col].dtype})")

    # ---- 3. Force date columns to remain as strings ----
    # The SQL pipeline's cte_clean_dates CTE handles the casting explicitly.
    date_cols = [c for c in df.columns if "date" in c.lower()]
    for col in date_cols:
        df[col] = df[col].astype(str)
        print(f"      Forced '{col}' to TEXT (string) for SQL-side casting.")

    # ---- 4. Validate critical columns exist ----
    print("[3/5] Validating critical columns...")
    required = ["customer_id", "order_date_raw", "order_status", "sales",
                 "order_id", "order_item_total"]
    missing = [c for c in required if c not in df.columns]
    if missing:
        print(f"  FATAL: Missing columns after normalization: {missing}")
        print(f"  Available columns: {list(df.columns)}")
        sys.exit(1)
    print("      All critical columns present. [OK]")

    # Quick data quality peek
    print(f"\n      Order Status distribution:")
    status_counts = df["order_status"].value_counts()
    for status, count in status_counts.items():
        pct = count / len(df) * 100
        print(f"        {status:<20s} {count:>7,}  ({pct:.1f}%)")

    null_customers = df["customer_id"].isna().sum()
    print(f"\n      NULL Customer IDs: {null_customers:,} ({null_customers/len(df)*100:.1f}%)")

    # ---- 5. Load into PostgreSQL ----
    print(f"\n[4/5] Connecting to PostgreSQL: {user}@{host}:{port}/{db}")
    conn_string = f"postgresql+psycopg2://{user}:{password}@{host}:{port}/{db}"
    engine = create_engine(conn_string)

    # Test connection
    with engine.connect() as conn:
        result = conn.execute(text("SELECT version()"))
        pg_version = result.scalar()
        print(f"      Connected: {pg_version[:60]}...")

    print(f"[5/5] Writing {len(df):,} rows to '{table_name}' (this may take 30-60s)...")
    start = time.time()
    df.to_sql(
        name=table_name,
        con=engine,
        if_exists="replace",    # idempotent: drop + recreate on each run
        index=False,
        method="multi",         # batch inserts for performance
        chunksize=5000,
    )
    elapsed = time.time() - start
    print(f"      Done. {len(df):,} rows loaded in {elapsed:.1f}s")

    # Verify row count in database
    with engine.connect() as conn:
        result = conn.execute(text(f"SELECT COUNT(*) FROM {table_name}"))
        db_count = result.scalar()
        print(f"      Verification: {db_count:,} rows in PostgreSQL table '{table_name}'")
        if db_count != len(df):
            print("      WARNING: Row count mismatch!")
        else:
            print("      Row counts match. [OK]")

    print("\n[OK] Data loading complete.\n")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Load DataCo Supply Chain CSV into PostgreSQL"
    )
    parser.add_argument("--csv", required=True, help="Path to DataCoSupplyChainDataset.csv")
    parser.add_argument("--host", default="localhost", help="PostgreSQL host (default: localhost)")
    parser.add_argument("--port", type=int, default=5432, help="PostgreSQL port (default: 5432)")
    parser.add_argument("--db", default="customer_clv", help="Database name (default: customer_clv)")
    parser.add_argument("--user", default="postgres", help="Database user (default: postgres)")
    parser.add_argument("--password", required=True, help="Database password")
    parser.add_argument("--table", default="supply_chain_raw", help="Target table (default: supply_chain_raw)")

    args = parser.parse_args()
    load_csv_to_postgres(
        csv_path=args.csv,
        host=args.host,
        port=args.port,
        db=args.db,
        user=args.user,
        password=args.password,
        table_name=args.table,
    )

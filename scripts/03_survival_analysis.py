"""
=============================================================================
 03_survival_analysis.py — Nonparametric Survival Analysis (lifelines)
=============================================================================
 Queries the mv_rfm_matrix from PostgreSQL and applies Kaplan-Meier estimation
 to track customer retention over time across different acquisition cohorts.

 Usage:
   python scripts/03_survival_analysis.py \
       --host localhost --port 5432 \
       --db customer_clv --user postgres --password YOUR_PASSWORD
=============================================================================
"""

import argparse
import os
import time

import matplotlib.pyplot as plt
import pandas as pd
from lifelines import KaplanMeierFitter
from lifelines.statistics import logrank_test
import sqlalchemy

def main():
    parser = argparse.ArgumentParser(description="Run Kaplan-Meier Survival Analysis")
    parser.add_argument("--host", default="localhost")
    parser.add_argument("--port", type=int, default=5432)
    parser.add_argument("--db", default="customer_clv")
    parser.add_argument("--user", default="postgres")
    parser.add_argument("--password", required=True)
    args = parser.parse_args()

    # Create output directory
    output_dir = os.path.join(os.path.dirname(os.path.dirname(__file__)), "outputs")
    os.makedirs(output_dir, exist_ok=True)

    print("\nPhase 2: Statistical Engine - Survival Analysis")
    print("-" * 60)
    
    # 1. Connect to DB
    print(f"Connecting to PostgreSQL: {args.user}@{args.host}:{args.port}/{args.db}")
    conn_string = f"postgresql+psycopg2://{args.user}:{args.password}@{args.host}:{args.port}/{args.db}"
    engine = sqlalchemy.create_engine(conn_string)

    # 2. Fetch Data
    print("Fetching RFM matrix data...")
    query = "SELECT * FROM mv_rfm_matrix WHERE is_guest = FALSE;"
    df = pd.read_sql(query, engine)
    print(f"Loaded {len(df):,} customers.")

    # 3. Prepare Survival Data
    # For a non-contractual setting, we'll approximate "churn" (the event) 
    # if the customer hasn't purchased in the holdout period (180 days).
    # Tenure 'T' is the total days since first order.
    # recency is days between first and last order.
    
    # We will use 'recency' as the duration for those who churned.
    # For those who are still active, they are right-censored, and their duration is 'T'.
    
    # Let's define active as: (calibration_end_date - last_order_date) < 180 days
    # To keep it simple based on the metrics we have:
    df['days_since_last_order'] = df['t'] - df['recency']
    df['churn_event'] = (df['days_since_last_order'] > 180).astype(int)
    
    # The actual observed survival duration
    # If churned, duration is how long they actually remained active (recency)
    # If censored, duration is their tenure (t)
    df['duration'] = df.apply(lambda row: row['recency'] if row['churn_event'] == 1 else row['t'], axis=1)

    # 4. Fit Kaplan-Meier
    print("\nFitting Kaplan-Meier Estimator...")
    kmf = KaplanMeierFitter()
    
    plt.figure(figsize=(10, 6))
    
    # Overall Curve
    kmf.fit(durations=df['duration'], event_observed=df['churn_event'], label='All Customers')
    kmf.plot_survival_function(ci_show=True)
    
    print("\n--- Cohort Log-Rank Test ---")
    cohorts = df['acquisition_cohort'].dropna().unique()
    
    # Fit individual cohorts
    for cohort in cohorts:
        idx = (df['acquisition_cohort'] == cohort)
        kmf.fit(durations=df['duration'][idx], event_observed=df['churn_event'][idx], label=cohort)
        kmf.plot_survival_function(ci_show=False)
        
    plt.title('Kaplan-Meier Survival Estimation by Acquisition Cohort')
    plt.xlabel('Days since First Purchase')
    plt.ylabel('Retention Probability')
    plt.grid(True, alpha=0.3)
    plt.tight_layout()
    
    plot_path = os.path.join(output_dir, "kaplan_meier_survival.png")
    plt.savefig(plot_path, dpi=300)
    print(f"\nSaved Survival Curve plot to: {plot_path}")

    # Log-Rank test between Q4 (Holiday) and Q2 (Spring) as an example
    if 'Q4_Holiday_Rush' in cohorts and 'Q2_Spring' in cohorts:
        idx_q4 = (df['acquisition_cohort'] == 'Q4_Holiday_Rush')
        idx_q2 = (df['acquisition_cohort'] == 'Q2_Spring')
        
        results = logrank_test(
            df['duration'][idx_q4], df['duration'][idx_q2],
            event_observed_A=df['churn_event'][idx_q4],
            event_observed_B=df['churn_event'][idx_q2]
        )
        print("\nLog-Rank Test: Q4_Holiday_Rush vs Q2_Spring")
        print(f"p-value: {results.p_value:.5f}")
        if results.p_value < 0.05:
            print("Conclusion: Statistically significant difference in retention.")
        else:
            print("Conclusion: No statistically significant difference.")

    print("\n[OK] Survival Analysis complete.\n")

if __name__ == "__main__":
    main()

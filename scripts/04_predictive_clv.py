"""
=============================================================================
 04_predictive_clv.py - Supervised Churn Prediction + CLV Estimation
=============================================================================
 Replaces the BG/NBD model (which degenerates to P(alive)=1.0 on
 contractual/B2B supply-chain data) with a supervised XGBoost binary
 classifier that learns churn from observed holdout-period behavior.

 Churn label definition (consistent with 03_survival_analysis.py):
   days_since_last_order = T - recency
   churned = 1  if days_since_last_order >  180 days (no purchase in ~6 months)
   retained = 0 if days_since_last_order <= 180 days

 Model pipeline:
   1. Feature engineering on RFM matrix
   2. Logistic Regression baseline
   3. XGBoost classifier (primary model)
   4. SHAP-style feature importance report
   5. Gamma-Gamma AOV model (still valid for repeat-purchaser AOV estimation)
   6. 6-month CLV = P(retained) * expected_6m_purchases * expected_aov

 Usage:
   python scripts/04_predictive_clv.py \\
       --host localhost --port 5432 \\
       --db customer_clv --user postgres --password YOUR_PASSWORD
=============================================================================
"""

import argparse
import os
import warnings
import numpy as np
import pandas as pd
import sqlalchemy

from sklearn.model_selection import StratifiedKFold, cross_val_score
from sklearn.linear_model import LogisticRegression
from sklearn.preprocessing import StandardScaler, LabelEncoder
from sklearn.calibration import CalibratedClassifierCV
from sklearn.metrics import (
    roc_auc_score, classification_report, confusion_matrix
)
from sklearn.pipeline import Pipeline
import xgboost as xgb
from lifetimes import GammaGammaFitter

warnings.filterwarnings("ignore")

# ─────────────────────────────────────────────────────────────────────────────
# Constants
# ─────────────────────────────────────────────────────────────────────────────
CHURN_THRESHOLD_DAYS = 180   # Consistent with 03_survival_analysis.py
PREDICT_HORIZON_DAYS = 180   # 6-month forward-looking CLV window
XGB_N_ESTIMATORS     = 400
XGB_MAX_DEPTH        = 5
XGB_LR               = 0.05
RANDOM_STATE         = 42

# Exponential decay half-life: number of days at which retention probability
# drops to 50%. Calibrated to the DataCo dataset's ~730-day median tenure.
# P(alive) = exp(-ln(2) / HALF_LIFE * days_since_last_order)
# At 0 days since last order  -> P = 1.00 (definitely active)
# At HALF_LIFE days           -> P = 0.50
# At 2*HALF_LIFE days         -> P = 0.25
DECAY_HALF_LIFE_DAYS = 270  # ~9 months: conservative for B2B supply chain


def build_features(df: pd.DataFrame) -> pd.DataFrame:
    """
    Engineer model features from the RFM matrix.
    Returns a copy with all feature columns added.

    ANTI-LEAKAGE DESIGN:
    The churn label is defined as (T - recency) > 180 days. Therefore the
    following features are EXCLUDED because the model can reconstruct the
    label from them:
      - recency           (direct component of the label)
      - T                 (direct component of the label)
      - frequency_per_month  (= frequency / (T/30), leaks T)
      - days_since_last_order  (= T - recency, IS the label)
      - recency_ratio          (= recency / T, proxy)

    Retained features capture genuine purchase *behavior* without encoding
    when the observation window ended.
    """
    df = df.copy()

    # ── Velocity ──────────────────────────────────────────────────────────
    df["velocity_ratio"]      = df["velocity_ratio"].fillna(1.0)

    # ── Log-scaled monetary value (reduces skew) ──────────────────────────
    df["log_monetary"]        = np.log1p(df["monetary_value"].fillna(0))

    # ── Cohort dummies ────────────────────────────────────────────────────
    df = pd.get_dummies(df, columns=["acquisition_cohort"], drop_first=True, dtype=float)

    # ── Velocity trend dummies ────────────────────────────────────────────
    df = pd.get_dummies(df, columns=["velocity_trend"], drop_first=True, dtype=float)

    # Fill any remaining NaNs
    df.fillna(0, inplace=True)

    return df


def get_feature_cols(df: pd.DataFrame) -> list[str]:
    """Return the list of numeric feature columns used for modeling.

    EXCLUDED (label leakage):
      - recency:  direct component of label (T - recency > 180)
      - T:        direct component of label
      - frequency_per_month:  frequency / (T/30), leaks T
      - days_since_last_order:  T - recency, IS the label
      - recency_ratio:  recency / T, proxy

    RETAINED: features that describe purchase *behavior* without encoding
    the observation window boundary.
    """
    base_features = [
        "frequency",                    # repeat purchase count
        "velocity_ratio",               # purchase acceleration/deceleration
        "log_monetary",                 # log(1 + avg order value)
        "avg_days_between_purchases",   # mean inter-purchase gap
        "latest_purchase_gap_days",     # gap before most recent purchase
        "total_orders",                 # total order count
    ]
    # Add any one-hot columns that were generated
    dummy_cols = [c for c in df.columns if
                  c.startswith("acquisition_cohort_") or c.startswith("velocity_trend_")]
    return base_features + dummy_cols


def main():
    parser = argparse.ArgumentParser(description="Supervised Churn CLV Modeling")
    parser.add_argument("--host",     default="localhost")
    parser.add_argument("--port",     type=int, default=5432)
    parser.add_argument("--db",       default="customer_clv")
    parser.add_argument("--user",     default="postgres")
    parser.add_argument("--password", required=True)
    args = parser.parse_args()

    output_dir = os.path.join(os.path.dirname(os.path.dirname(__file__)), "outputs")
    os.makedirs(output_dir, exist_ok=True)

    print("\nPhase 2: Statistical Engine — Supervised Churn + CLV Modeling")
    print("=" * 65)

    # ──────────────────────────────────────────────────────────────────────
    # 1. Load Data
    # ──────────────────────────────────────────────────────────────────────
    print(f"\n[1/6] Connecting to PostgreSQL: {args.user}@{args.host}:{args.port}/{args.db}")
    conn_str = (
        f"postgresql+psycopg2://{args.user}:{args.password}"
        f"@{args.host}:{args.port}/{args.db}"
    )
    engine = sqlalchemy.create_engine(conn_str)

    print("      Fetching RFM matrix (non-guest customers only)...")
    query = """
        SELECT
            customer_id,
            frequency,
            recency,
            t,
            monetary_value,
            avg_days_between_purchases,
            latest_purchase_gap_days,
            velocity_ratio,
            velocity_trend,
            acquisition_cohort,
            total_orders,
            total_revenue
        FROM mv_rfm_matrix
        WHERE is_guest = FALSE
    """
    df = pd.read_sql(query, engine)
    print(f"      Loaded {len(df):,} customers.")

    # ──────────────────────────────────────────────────────────────────────
    # 2. Build Churn Label
    # ──────────────────────────────────────────────────────────────────────
    print(f"\n[2/6] Engineering churn label  (threshold: {CHURN_THRESHOLD_DAYS} days silence)")
    df["days_since_last_order"] = df["t"] - df["recency"]
    df["churned"]               = (df["days_since_last_order"] > CHURN_THRESHOLD_DAYS).astype(int)

    churn_rate = df["churned"].mean()
    print(f"      Churned:  {df['churned'].sum():,}  ({churn_rate:.1%})")
    print(f"      Retained: {(df['churned'] == 0).sum():,}  ({1 - churn_rate:.1%})")

    if churn_rate < 0.01 or churn_rate > 0.99:
        print("\n  !!  WARNING: Extreme class imbalance detected. Adjust CHURN_THRESHOLD_DAYS.")

    # ──────────────────────────────────────────────────────────────────────
    # 3. Feature Engineering
    # ──────────────────────────────────────────────────────────────────────
    print("\n[3/6] Encoding features...")
    df_feat = build_features(df)
    feature_cols = get_feature_cols(df_feat)

    # Keep only columns that actually exist after encoding
    feature_cols = [c for c in feature_cols if c in df_feat.columns]

    X = df_feat[feature_cols].values
    y = df_feat["churned"].values
    print(f"      Feature matrix: {X.shape[0]:,} rows × {X.shape[1]} features")

    # ──────────────────────────────────────────────────────────────────────
    # 4. Cross-validated Model Comparison
    # ──────────────────────────────────────────────────────────────────────
    print("\n[4/6] Training and cross-validating models (5-fold stratified CV)...")
    cv = StratifiedKFold(n_splits=5, shuffle=True, random_state=RANDOM_STATE)

    # ── Logistic Regression baseline ──────────────────────────────────────
    lr_pipe = Pipeline([
        ("scaler", StandardScaler()),
        ("lr",     LogisticRegression(max_iter=1000, random_state=RANDOM_STATE))
    ])
    lr_auc = cross_val_score(lr_pipe, X, y, cv=cv, scoring="roc_auc")
    print(f"\n      Logistic Regression  AUC: {lr_auc.mean():.4f}  (±{lr_auc.std():.4f})")

    # ── XGBoost primary model ─────────────────────────────────────────────
    scale_pos_weight = (y == 0).sum() / max((y == 1).sum(), 1)  # Handle imbalance
    xgb_base = xgb.XGBClassifier(
        n_estimators      = XGB_N_ESTIMATORS,
        max_depth         = XGB_MAX_DEPTH,
        learning_rate     = XGB_LR,
        subsample         = 0.8,
        colsample_bytree  = 0.8,
        scale_pos_weight  = scale_pos_weight,
        eval_metric       = "auc",
        random_state      = RANDOM_STATE,
        verbosity         = 0,
    )
    xgb_auc = cross_val_score(xgb_base, X, y, cv=cv, scoring="roc_auc")
    print(f"      XGBoost              AUC: {xgb_auc.mean():.4f}  (+-{xgb_auc.std():.4f})")

    # ── Calibrate probabilities (isotonic regression via 5-fold CV) ───────
    # Without calibration, XGBoost outputs near-0 / near-1 probabilities
    # on this dataset. CalibratedClassifierCV learns a monotonic mapping from
    # raw scores to proper probabilities on held-out folds.
    print("\n      Applying isotonic probability calibration (5-fold CV)...")
    xgb_model = CalibratedClassifierCV(xgb_base, method="isotonic", cv=5)
    xgb_model.fit(X, y)

    # Predicted churn probability (P(churn=1))
    churn_prob = xgb_model.predict_proba(X)[:, 1]
    # Convert to P(retained) = P(alive)
    df["probability_alive"] = 1.0 - churn_prob

    print(f"\n      probability_alive distribution:")
    print(pd.Series(df["probability_alive"]).describe().round(4).to_string())

    # -- Feature importance (average across calibrated estimators) ---------
    # CalibratedClassifierCV wraps multiple fitted base estimators (one per
    # fold). Average their feature importances for reporting.
    importances = np.mean(
        [est.estimator.feature_importances_ for est in xgb_model.calibrated_classifiers_],
        axis=0
    )
    importance = pd.Series(importances, index=feature_cols).sort_values(ascending=False)
    print(f"\n      Top 10 churn predictors:")
    print(importance.head(10).round(4).to_string())

    # ──────────────────────────────────────────────────────────────────────
    # 5. Gamma-Gamma AOV Model (repeat purchasers only)
    # ──────────────────────────────────────────────────────────────────────
    print("\n[5/6] Fitting Gamma-Gamma AOV model...")
    repeat_df = df[(df["frequency"] > 0) & (df["monetary_value"] > 0)].copy()
    print(f"      Repeat purchasers eligible for Gamma-Gamma: {len(repeat_df):,}")

    corr = repeat_df[["frequency", "monetary_value"]].corr().iloc[0, 1]
    print(f"      Pearson Correlation (Freq vs Monetary): {corr:.4f}")
    if abs(corr) < 0.3:
        print("      -> Independence assumption holds.")
    else:
        print("      -> WARNING: High correlation. Gamma-Gamma assumptions may be weak.")

    ggf = GammaGammaFitter(penalizer_coef=0.01)
    ggf.fit(repeat_df["frequency"], repeat_df["monetary_value"])
    repeat_df["expected_aov"] = ggf.conditional_expected_average_profit(
        repeat_df["frequency"],
        repeat_df["monetary_value"]
    )

    df = df.merge(
        repeat_df[["customer_id", "expected_aov"]],
        on="customer_id",
        how="left"
    )

    # ──────────────────────────────────────────────────────────────────────
    # 6. Expected Purchases & CLV Calculation
    # ──────────────────────────────────────────────────────────────────────
    # Expected 6-month purchases:
    #   For retained customers -> project their historical purchase rate forward
    #   Rate = frequency / T (in 30-day months) * 6 months, scaled by P(retained)
    df["purchase_rate_per_month"] = df["frequency"] / (df["t"] / 30.0).replace(0, np.nan)
    df["expected_6m_purchases"]   = (
        df["purchase_rate_per_month"] * 6.0 * df["probability_alive"]
    ).fillna(0)

    df["expected_aov"]     = df["expected_aov"].fillna(0)
    df["predicted_6m_clv"] = df["expected_6m_purchases"] * df["expected_aov"]

    # ── Exponential decay retention score ─────────────────────────────────
    # A second, fully interpretable retention signal that does NOT depend on
    # the XGBoost model. Uses the customer's recency gap directly.
    #   P_decay = exp(-ln(2) / half_life * days_since_last_order)
    # This produces a smooth 0-1 continuous score suitable for presentation.
    # It is NOT used for CLV calculation — it is a dashboard-only display signal.
    df["days_since_last_order"] = (df["t"] - df["recency"]).clip(lower=0)
    decay_lambda = np.log(2) / DECAY_HALF_LIFE_DAYS
    df["retention_score"] = np.exp(-decay_lambda * df["days_since_last_order"]).round(4)

    # ──────────────────────────────────────────────────────────────────────
    # 7. Output
    # ──────────────────────────────────────────────────────────────────────
    print("\n[6/6] Exporting results...")

    output_cols = [
        "customer_id",
        "probability_alive",
        "retention_score",
        "days_since_last_order",
        "expected_6m_purchases",
        "expected_aov",
        "predicted_6m_clv",
    ]
    output_df = df[output_cols].copy()
    for col in ["probability_alive", "retention_score",
                "expected_6m_purchases", "expected_aov", "predicted_6m_clv"]:
        output_df[col] = output_df[col].round(4)

    print("\n      Sample (top 5 by CLV):")
    print(output_df.sort_values("predicted_6m_clv", ascending=False).head().to_string(index=False))

    # CSV
    csv_path = os.path.join(output_dir, "predicted_clv_output.csv")
    output_df.to_csv(csv_path, index=False)
    print(f"\n      -> CSV exported: {csv_path}")

    # PostgreSQL
    table_name = "predicted_clv_output"
    print(f"      -> Injecting into PostgreSQL table '{table_name}'...")
    output_df.to_sql(
        name      = table_name,
        con       = engine,
        if_exists = "replace",
        index     = False,
        chunksize = 5000,
        method    = "multi",
    )
    print("      -> Database injection complete.")

    # -- Segment summary ---------------------------------------------------
    print("\n-- Retention Segment Summary ----------------------------------")
    output_df["segment"] = pd.cut(
        output_df["probability_alive"],
        bins   = [0, 0.25, 0.50, 0.75, 1.001],
        labels = ["High Risk (0-25%)", "At Risk (25-50%)",
                  "Stable (50-75%)",   "Loyal (75-100%)"],
    )
    print(output_df.groupby("segment", observed=True)["customer_id"].count().to_string())

    print("\n[OK] Supervised Churn + CLV modeling complete.\n")


if __name__ == "__main__":
    main()

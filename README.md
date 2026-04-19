<div align="center">

# 📊 Predictive Customer Lifetime Value & Survival Analysis

**Transforming 180,500 raw supply chain transactions into forward-looking revenue predictions.**

[![Python](https://img.shields.io/badge/Python-3.10+-3776AB?style=for-the-badge&logo=python&logoColor=white)](https://python.org)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-14+-336791?style=for-the-badge&logo=postgresql&logoColor=white)](https://postgresql.org)
[![XGBoost](https://img.shields.io/badge/XGBoost-Churn_Model-FF6600?style=for-the-badge)](https://xgboost.readthedocs.io)
[![License: MIT](https://img.shields.io/badge/License-MIT-green?style=for-the-badge)](LICENSE)

</div>

---

## 🎯 Business Problem

Most e-commerce analytics looks **backward** — reporting on what customers spent last quarter. This project looks **forward**.

Using three years of messy, real-world supply chain transaction data, this pipeline predicts:

- **Who is about to churn** (Churn Probability via calibrated XGBoost)
- **How much they'll spend** if retained (Gamma-Gamma Average Order Value model)
- **Their 6-Month Predicted CLV** — a single dollar figure representing a customer's future revenue potential

> **Key result:** The pipeline identifies customers by retention segment (Loyal / Stable / At-Risk / High Risk), enabling marketing teams to deploy targeted win-back campaigns that protect predicted future revenue.

---

## 🖥️ Live Dashboard Preview

![Dashboard Preview](assets/dashboard_preview.png)

*The interactive dashboard segments customers by churn risk and predicted 6-month CLV. Built with vanilla HTML/CSS/JS, served locally via Python.*

> **Kaplan-Meier Survival Curves** by acquisition cohort are generated in `outputs/kaplan_meier_survival.png` after running the pipeline.

---

## 🏗️ Technical Architecture

This project follows a strict **"SQL First, Python Second"** philosophy. The database does the heavy lifting of transformation; Python handles statistical modeling.

```
Raw CSV (180,500 rows)
        │
        ▼
┌─────────────────────────────────────────────┐
│         PostgreSQL — CTE Pipeline           │
│                                             │
│  cte_clean_dates      → Normalize timestamps│
│  cte_filter_anomalies → Drop FRAUD/CANCELED │
│  cte_guest_isolation  → Isolate guest users │
│  cte_purchase_velocity→ LAG/LEAD window fns │
│  cte_dynamic_cohorts  → Seasonal cohorting  │
│                                             │
│  OUTPUT: mv_rfm_matrix (materialized view)  │
└──────────────────┬──────────────────────────┘
                   │
                   ▼
┌─────────────────────────────────────────────┐
│     Python Statistical Engine               │
│                                             │
│  03_survival_analysis.py                    │
│    → Kaplan-Meier Estimator (lifelines)     │
│    → Log-Rank Cohort Significance Test      │
│                                             │
│  04_predictive_clv.py                       │
│    → XGBoost Churn Classifier (calibrated)  │
│    → Gamma-Gamma AOV Model (lifetimes)      │
│    → 6-Month CLV = P(alive) × freq × AOV   │
└──────────────────┬──────────────────────────┘
                   │
                   ▼
         predicted_clv_output.csv
         PostgreSQL: predicted_clv_output table
                   │
                   ▼
         Interactive HTML Dashboard
```

---

## 🔬 Methodology

### Phase 1 — Advanced SQL Engineering (ETL)

The raw DataCo dataset contains 53 columns and ~180,500 rows of transactional data — including fraudulent orders, guest checkouts, and malformed timestamps. A sequential **Common Table Expression (CTE) pipeline** handles all cleansing:

| CTE Step | Purpose |
|---|---|
| `cte_clean_dates` | Casts string timestamps (`1/16/2018 11:45`) to `DATE` type for accurate tenure calculation |
| `cte_filter_anomalies` | Excludes `CANCELED` and `SUSPECTED_FRAUD` orders to prevent CLV inflation |
| `cte_guest_isolation` | Groups NULL Customer IDs into a `Guest_Checkout` bucket — excluded from predictive models |
| `cte_purchase_velocity` | Uses **`LAG()` / `LEAD()` Window Functions** to calculate day-variance between consecutive orders, producing an acceleration/deceleration trend per customer |
| `cte_dynamic_cohorts` | Assigns seasonal acquisition cohorts (`Q4_Holiday_Rush`, `Q2_Spring`, etc.) via `CASE WHEN` on `MIN(order_date)` |

**Output:** A materialized view `mv_rfm_matrix` with one row per customer, containing: `frequency`, `recency`, `t` (tenure), `monetary_value`, `velocity_ratio`, `velocity_trend`, and `acquisition_cohort`.

### Phase 2 — The Statistical Engine

#### Kaplan-Meier Survival Analysis (`03_survival_analysis.py`)
- Fits a **Kaplan-Meier estimator** to model the probability that a customer remains active over time.
- Plots individual survival curves per acquisition cohort.
- Runs a **Log-Rank test** between cohorts (e.g., Q4 Holiday vs. Q2 Spring) to determine if differences in retention are statistically significant.

#### Predictive CLV Modeling (`04_predictive_clv.py`)

**Churn Model — XGBoost Classifier (upgraded from BG/NBD)**

The classic BG/NBD (Buy Till You Die) model degenerates to P(alive) = 1.0 on B2B supply chain data due to contractual purchasing patterns. This project replaces it with a **supervised XGBoost binary classifier**:

- **Label:** `churned = 1` if a customer has been silent for >180 days (6-month holdout).
- **Features:** Purchase `frequency`, `velocity_ratio`, log-scaled monetary value, `avg_days_between_purchases`, `latest_purchase_gap_days`, `total_orders`, acquisition cohort dummies, and velocity trend dummies.
- **Anti-Leakage:** `recency`, `T` (tenure), `frequency_per_month`, `days_since_last_order`, and `recency_ratio` are all intentionally excluded — each is a direct or indirect mathematical component of the churn label (`T - recency > 180`). Their removal ensures the model learns genuine behavioral patterns rather than reconstructing the label.
- **Calibration:** Raw XGBoost scores are calibrated using **Isotonic Regression** (5-fold CV) to produce properly distributed probabilities rather than near-0/near-1 extremes.
- **Validation:** 5-fold stratified cross-validation. XGBoost AUC: **0.8887** (±0.0089); Logistic Regression baseline AUC: 0.8018 (±0.0137).

**AOV Model — Gamma-Gamma Fitter**

The [Gamma-Gamma model](https://lifetimes.readthedocs.io/en/latest/Gamma-Gamma%20model%20of%20monetary%20value.html) estimates the **expected average order value** of a customer's future transactions. It operates on repeat purchasers only and assumes independence between purchase frequency and monetary value (verified via Pearson correlation check).

**Final CLV Formula:**

```
Predicted_6M_CLV = P(Alive) × (purchase_rate_per_month × 6) × Expected_AOV
```

### Phase 3 — Business Dashboard

An interactive HTML/CSS/JS dashboard visualizes:
- **Churn Risk Distribution** — histogram of `probability_alive` across the customer base
- **Retention Segments** — customers bucketed into Loyal (75–100%), Stable (50–75%), At-Risk (25–50%), High Risk (0–25%)
- **Top CLV Customers** — ranked table of highest `predicted_6m_clv` values

---

## 📁 Project Structure

```
predictive-clv-survival-analysis/
│
├── assets/
│   └── dashboard_preview.png       # Dashboard screenshot
│
├── data/
│   └── README.md                   # Dataset download instructions (Mendeley)
│
├── dashboard/
│   ├── index.html                  # Main dashboard UI
│   ├── style.css                   # Styling
│   └── script.js                   # Chart rendering & data loading
│
├── outputs/
│   ├── kaplan_meier_survival.png   # Generated survival curve plot
│   └── predicted_clv_output.csv   # Final model output (gitignored if large)
│
├── scripts/
│   ├── load_dataset.py             # Loads raw CSV into PostgreSQL
│   ├── 03_survival_analysis.py     # Kaplan-Meier + Log-Rank analysis
│   ├── 04_predictive_clv.py        # XGBoost churn + Gamma-Gamma CLV
│   └── execute_pipeline.py         # Orchestrates full pipeline run
│
├── sql/
│   ├── 01_rfm_pipeline.sql         # Multi-step CTE pipeline → RFM matrix
│   └── 02_validation_queries.sql   # Data integrity audit queries
│
├── .gitignore
├── CONTRIBUTING.md
├── LICENSE
├── README.md
└── requirements.txt
```

---

## 🚀 Quick Start

### Prerequisites
- Python 3.10+
- PostgreSQL 14+
- ~200MB free disk space for the dataset

### 1. Clone & Install

```bash
git clone https://github.com/YOUR_USERNAME/predictive-clv-survival-analysis.git
cd predictive-clv-survival-analysis
python -m venv .venv && .venv\Scripts\activate   # Windows
pip install -r requirements.txt
```

### 2. Download the Dataset

Follow the instructions in [`data/README.md`](data/README.md) to download the DataCo dataset from Mendeley and place it in `outputs/`.

### 3. Set Up PostgreSQL & Run the Pipeline

```bash
# Load raw data into PostgreSQL
python scripts/load_dataset.py --password YOUR_PG_PASSWORD

# Run SQL RFM pipeline (in psql or pgAdmin)
# Execute: sql/01_rfm_pipeline.sql

# Run survival analysis
python scripts/03_survival_analysis.py --password YOUR_PG_PASSWORD

# Run predictive CLV model
python scripts/04_predictive_clv.py --password YOUR_PG_PASSWORD
```

### 4. Launch the Dashboard

```bash
python launch_dashboard.py
# Opens: http://localhost:8000/dashboard/index.html
```

---

## 📦 Dependencies

See [`requirements.txt`](requirements.txt) for the full list. Key libraries:

| Library | Role |
|---|---|
| `pandas` / `numpy` | Data manipulation |
| `sqlalchemy` + `psycopg2` | PostgreSQL I/O |
| `lifelines` | Kaplan-Meier, Log-Rank tests |
| `lifetimes` | Gamma-Gamma AOV model |
| `xgboost` | Churn classification |
| `scikit-learn` | Calibration, cross-validation, metrics |
| `matplotlib` / `seaborn` | Survival curve plots |

---

## 📊 Dataset

**DataCo Smart Supply Chain & E-Commerce Dataset**
- **Source:** [Mendeley Data](https://data.mendeley.com/datasets/8gx2fvg2k6/5)
- **Scale:** ~180,500 transactional records, 53 fields, 36-month horizon
- **Domain:** Global e-commerce supply chain (DataCo Global)

> Constante, F., Silva, F., & Pereira, A. (2019). *DataCo Smart Supply Chain for Big Data Analysis*. Mendeley Data, V5. https://doi.org/10.17632/8gx2fvg2k6.5

---

## 📄 License

This project is licensed under the [MIT License](LICENSE).

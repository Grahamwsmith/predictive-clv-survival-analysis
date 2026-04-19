Main Project Plan (README.md)
# Predictive Customer Lifetime Value & Survival Analysis

## Executive Summary & Business Problem
Traditional e-commerce reporting often focuses exclusively on historical metrics, looking backward at what cohorts have spent [1]. This project transitions from historical reporting to predictive analytics [1]. Using raw, unpolished point-of-sale data from a global supply chain, this project aims to predict future purchasing behavior and identify precise churn risks in a non-contractual retail setting [1]. By leveraging probabilistic machine learning models and nonparametric statistics, the goal is to identify high-value, high-risk customers before they churn, allowing marketing teams to deploy targeted win-back campaigns that protect future revenue [1].

## The Dataset
To demonstrate the ability to handle messy, real-world data pipelines, this project utilizes academic-grade data rather than pre-cleaned tutorial datasets [2].
*   **Domain:** E-commerce supply chain (DataCo Global), tracking orders from placement to final delivery [3].
*   **Source:** [Mendeley Data - DataCo Smart Supply Chain & E-Commerce Dataset](https://data.mendeley.com/datasets/8gx2fvg2k6/5) [3].
*   **Scale:** ~180,500 transactional records spanning a 36-month horizon [2].
*   **Rationale:** Provides the crucial 1-to-3 year time horizon required to train predictive models, allowing the final 6 months to be held out for model validation [2]. It includes retail realities like fraudulent orders, canceled transactions, and missing identifiers that must be programmatically engineered [2].

## Tech Stack
*   **Data Engineering:** SQL (PostgreSQL) / Python (Pandas) [4].
*   **Statistical Modeling:** Python (`lifelines`, `Lifetimes`/`PyMC`) & R [4].
*   **Visualization:** Tableau Creator Suite [4].

## Methodology

### Phase 1: Advanced Data Engineering & Transformation (ETL)
**Objective:** Architect a robust, production-grade SQL pipeline to transform raw, unpolished transactional data into a clean, predictive-ready RFM (Recency, Frequency, Monetary) matrix [4].

*   **The Multi-Step CTE Cleansing Pipeline:** The extraction is built using a sequential Common Table Expression (CTE) pipeline to ensure modular, readable, and scalable code without relying on inefficient subqueries [4].
    *   **Fraud & Anomaly Filtering:** Sequentially isolates and removes rows where Order Status is 'CANCELED' or 'SUSPECTED_FRAUD' to prevent artificially inflating predictive Lifetime Value [5].
    *   **Guest Checkout Isolation:** Handles null Customer IDs, grouping them into an aggregated `Guest_Checkout` bucket to quantify their revenue percentage while excluding them from predictive models [5].
    *   **Date Normalization:** Casts messy timestamps into standard `YYYY-MM-DD` formats to ensure perfectly accurate tenure calculations [5].
*   **Dynamic Cohorting & Feature Engineering:**
    *   **Dynamic Seasonal Cohorting:** Uses conditional `CASE WHEN` logic based on first purchase dates to categorize customers into acquisition cohorts (e.g., "Q4 Holiday Rush" vs. "Q2 Off-Season") [6].
    *   **Purchase Velocity:** Utilizes advanced Window Functions (`LAG()` and `LEAD()`) to calculate the exact variance in days between purchases, identifying if a buying cycle is accelerating or decelerating [6].
*   **The Final RFM Matrix Output:** The pipeline culminates in an aggregated table featuring: Frequency, Recency, Tenure, Monetary Value, Velocity Trend, and Acquisition Cohort [7].

### Phase 2: The Statistical Engine
**Objective:** Apply rigorous statistical techniques to calculate precise churn probabilities and expected future value [8].

*   **Nonparametric Survival Analysis:** Analyzes the customer decay curve using the `lifelines` library to plot Kaplan-Meier estimators and visually calculate month-over-month active probabilities [8]. Uses a Log-Rank test to compare survival curves of distinct cohorts for statistical significance [8].
*   **Predictive CLV Modeling:**
    *   **BG/NBD Model (Buy Till You Die):** Predicts expected transactions in the next 6 months and outputs the precise "Probability Alive" (churn risk) [9].
    *   **Gamma-Gamma Model:** Predicts the expected Average Order Value (AOV) of future transactions, after verifying the lack of correlation between Frequency and Monetary Value [9].
*   **Final Output:** Multiplies expected transactions by expected AOV to append a `Predicted_6_Month_CLV` column [10].

### Phase 3: Business Translation & Presentation
**Objective:** Translate complex probabilistic outputs into a dashboard that non-technical stakeholders can use to drive immediate revenue [10].

*   **Tableau Dashboard:**
    *   **Cohort Heatmap:** A standard triangular grid showing historical retention rates [10].
    *   **Action Matrix (Scatterplot):** Segments the customer base with "Churn Probability" on the X-axis and "Predicted CLV" on the Y-axis [10]. Includes interactive filters to isolate the "High Risk + High Future Value" quadrant [11].
*   **Final Deliverables:**
    *   This professionally documented GitHub Repository housing raw SQL, Python scripts, and exported CSVs [11].
    *   **Executive Video Pitch:** A 3-minute screen recording demonstrating the dashboard, focusing on ROI (e.g., identifying 450 high-value customers with >80% churn probability to protect ~$50,000 in future predicted revenue) [11].
-- =============================================================================
-- 02_validation_queries.sql — Phase 1 Data Quality Audit
-- =============================================================================
-- Run these queries AFTER executing 01_rfm_pipeline.sql to verify data
-- integrity at each stage of the CTE pipeline.
--
-- Sections:
--   A. Raw table audit (supply_chain_raw)
--   B. Filter impact analysis (CANCELED + SUSPECTED_FRAUD removal)
--   C. Guest checkout quantification
--   D. RFM matrix integrity checks
--   E. Monetary value cross-check (Sales vs. Order Item Total)
--   F. Velocity metric sanity checks
--   G. BG/NBD readiness validation
-- =============================================================================


-- =============================================
-- A. RAW TABLE AUDIT
-- =============================================

-- A1: Total row count in staging table
SELECT 'A1: Raw row count' AS check_name, COUNT(*) AS value
FROM supply_chain_raw;

-- A2: Date range in raw data (parsed from TEXT)
SELECT
    'A2: Date range' AS check_name,
    MIN(TO_DATE(SPLIT_PART(order_date_raw, ' ', 1), 'MM/DD/YYYY'))  AS min_date,
    MAX(TO_DATE(SPLIT_PART(order_date_raw, ' ', 1), 'MM/DD/YYYY'))  AS max_date,
    AGE(
        MAX(TO_DATE(SPLIT_PART(order_date_raw, ' ', 1), 'MM/DD/YYYY')),
        MIN(TO_DATE(SPLIT_PART(order_date_raw, ' ', 1), 'MM/DD/YYYY'))
    )                                                                AS date_span
FROM supply_chain_raw
WHERE order_date_raw IS NOT NULL AND order_date_raw != 'nan';

-- A3: Order Status distribution (before filtering)
SELECT
    'A3' AS section,
    order_status,
    COUNT(*)                              AS row_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER(), 2) AS pct_of_total
FROM supply_chain_raw
GROUP BY order_status
ORDER BY row_count DESC;


-- =============================================
-- B. FILTER IMPACT ANALYSIS
-- =============================================

-- B1: Rows removed by anomaly filter
SELECT
    'B1: Anomaly filter impact' AS check_name,
    COUNT(*) FILTER (WHERE order_status IN ('CANCELED', 'SUSPECTED_FRAUD'))
        AS rows_removed,
    COUNT(*) FILTER (WHERE order_status NOT IN ('CANCELED', 'SUSPECTED_FRAUD'))
        AS rows_retained,
    ROUND(
        COUNT(*) FILTER (WHERE order_status IN ('CANCELED', 'SUSPECTED_FRAUD'))
        * 100.0 / COUNT(*), 2
    ) AS pct_removed
FROM supply_chain_raw;

-- B2: Revenue excluded by anomaly filter
SELECT
    'B2: Revenue excluded' AS check_name,
    SUM(CASE WHEN order_status IN ('CANCELED', 'SUSPECTED_FRAUD') THEN sales ELSE 0 END)
        AS revenue_excluded,
    SUM(CASE WHEN order_status NOT IN ('CANCELED', 'SUSPECTED_FRAUD') THEN sales ELSE 0 END)
        AS revenue_retained
FROM supply_chain_raw;


-- =============================================
-- C. GUEST CHECKOUT QUANTIFICATION
-- =============================================

-- C1: NULL Customer ID count
SELECT
    'C1: Guest checkout rows' AS check_name,
    COUNT(*) FILTER (WHERE customer_id IS NULL)     AS null_customer_rows,
    COUNT(*) FILTER (WHERE customer_id IS NOT NULL)  AS identified_customer_rows,
    ROUND(
        COUNT(*) FILTER (WHERE customer_id IS NULL) * 100.0 / COUNT(*), 2
    ) AS null_pct
FROM supply_chain_raw;

-- C2: Guest revenue (from the materialized view)
SELECT * FROM v_guest_revenue;


-- =============================================
-- D. RFM MATRIX INTEGRITY CHECKS
-- =============================================

-- D1: Row counts in materialized view
SELECT
    'D1: MV row count' AS check_name,
    COUNT(*)                                       AS total_customers,
    COUNT(*) FILTER (WHERE is_guest = FALSE)       AS model_eligible,
    COUNT(*) FILTER (WHERE is_guest = TRUE)        AS guest_buckets,
    COUNT(*) FILTER (WHERE frequency = 0)          AS single_purchase,
    COUNT(*) FILTER (WHERE frequency > 0)          AS repeat_purchasers
FROM mv_rfm_matrix;

-- D2: RFM dimension distribution (non-guests only)
SELECT
    'D2: RFM stats' AS check_name,
    ROUND(AVG(frequency)::NUMERIC, 2)       AS avg_frequency,
    ROUND(AVG(recency)::NUMERIC, 1)         AS avg_recency_days,
    ROUND(AVG(T)::NUMERIC, 1)               AS avg_tenure_days,
    ROUND(AVG(monetary_value)::NUMERIC, 2)  AS avg_monetary_value,
    MIN(frequency)                 AS min_frequency,
    MAX(frequency)                 AS max_frequency,
    PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY frequency) AS median_frequency,
    PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY frequency) AS p95_frequency
FROM mv_rfm_matrix
WHERE is_guest = FALSE;

-- D3: Verify constraint: recency <= T for all customers
-- (A customer can't have a purchase after the calibration cutoff)
SELECT
    'D3: recency <= T check' AS check_name,
    COUNT(*) FILTER (WHERE recency > T)  AS violations,
    COUNT(*)                              AS total
FROM mv_rfm_matrix
WHERE is_guest = FALSE;

-- D4: Verify constraint: frequency >= 0
SELECT
    'D4: frequency >= 0 check' AS check_name,
    COUNT(*) FILTER (WHERE frequency < 0)  AS violations
FROM mv_rfm_matrix;

-- D5: Calibration date confirmation
SELECT DISTINCT
    'D5: Calibration boundary' AS check_name,
    observation_start,
    calibration_end_date,
    observation_end,
    AGE(calibration_end_date, observation_start) AS calibration_span,
    AGE(observation_end, calibration_end_date)   AS holdout_span
FROM mv_rfm_matrix;


-- =============================================
-- E. MONETARY VALUE CROSS-CHECK
-- =============================================
-- Compare "Sales"-derived monetary_value against "Order Item Total"-derived
-- monetary_value_crosscheck. Large divergences indicate potential data issues.

-- E1: Aggregate comparison
SELECT
    'E1: Monetary cross-check' AS check_name,
    ROUND(AVG(monetary_value)::NUMERIC, 2)            AS avg_mv_sales,
    ROUND(AVG(monetary_value_crosscheck)::NUMERIC, 2) AS avg_mv_order_item_total,
    ROUND(
        (AVG(monetary_value) - AVG(monetary_value_crosscheck))::NUMERIC, 2
    )                                        AS avg_difference,
    ROUND(
        CORR(monetary_value, monetary_value_crosscheck)::NUMERIC, 4
    )                                        AS correlation
FROM mv_rfm_matrix
WHERE is_guest = FALSE
  AND frequency > 0;

-- E2: Customers with large divergence (> 20%)
SELECT
    'E2: Large divergences' AS check_name,
    COUNT(*) AS customers_with_divergence
FROM mv_rfm_matrix
WHERE is_guest = FALSE
  AND frequency > 0
  AND ABS(monetary_value - monetary_value_crosscheck)
      / NULLIF(monetary_value, 0) > 0.20;


-- =============================================
-- F. VELOCITY METRIC SANITY CHECKS
-- =============================================

-- F1: Velocity trend distribution
SELECT
    'F1' AS section,
    velocity_trend,
    COUNT(*)                                AS customer_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER(), 1) AS pct
FROM mv_rfm_matrix
WHERE is_guest = FALSE
GROUP BY velocity_trend
ORDER BY customer_count DESC;

-- F2: Average gap by velocity category
SELECT
    'F2' AS section,
    velocity_trend,
    ROUND(AVG(avg_days_between_purchases), 1) AS avg_gap_days,
    ROUND(AVG(velocity_ratio), 3)             AS avg_velocity_ratio,
    COUNT(*)                                  AS n
FROM mv_rfm_matrix
WHERE is_guest = FALSE
  AND velocity_trend != 'Single_Purchase'
GROUP BY velocity_trend
ORDER BY avg_velocity_ratio;


-- =============================================
-- G. BG/NBD READINESS VALIDATION
-- =============================================
-- The BG/NBD model requires frequency >= 0, recency >= 0, T > 0.
-- The Gamma-Gamma model requires frequency > 0 and monetary_value > 0.

-- G1: BG/NBD eligible customers
SELECT
    'G1: BG/NBD eligible' AS check_name,
    COUNT(*) FILTER (WHERE frequency >= 0 AND recency >= 0 AND T > 0)
        AS bgnbd_eligible,
    COUNT(*)
        AS total_non_guest
FROM mv_rfm_matrix
WHERE is_guest = FALSE;

-- G2: Gamma-Gamma eligible customers
SELECT
    'G2: Gamma-Gamma eligible' AS check_name,
    COUNT(*) FILTER (WHERE frequency > 0 AND monetary_value > 0)
        AS gg_eligible,
    COUNT(*) FILTER (WHERE frequency > 0)
        AS repeat_customers
FROM mv_rfm_matrix
WHERE is_guest = FALSE;

-- G3: Spot-check — Top 10 customers by total revenue
SELECT
    customer_id,
    frequency,
    recency,
    T,
    ROUND(monetary_value::NUMERIC, 2)      AS monetary_value,
    ROUND(total_revenue::NUMERIC, 2)       AS total_revenue,
    velocity_trend,
    acquisition_cohort,
    first_order_date,
    last_order_date
FROM mv_rfm_matrix
WHERE is_guest = FALSE
ORDER BY total_revenue DESC
LIMIT 10;

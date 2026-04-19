-- =============================================================================
-- 01_rfm_pipeline.sql — Sequential CTE Pipeline → Materialized RFM Matrix
-- =============================================================================
-- Predictive Customer Lifetime Value & Survival Analysis
-- Phase 1: Advanced Data Engineering & Transformation (ETL)
--
-- Target:     PostgreSQL 15+
-- Input:      supply_chain_raw (loaded via scripts/load_dataset.py)
-- Output:     mv_rfm_matrix (materialized view, customer-level)
--             v_guest_revenue (regular view, macro-reporting)
--
-- CTE Execution Order:
--   1. cte_date_boundaries     → Derive calibration/holdout split dynamically
--   2. cte_clean_dates         → Cast TEXT timestamps → DATE, select needed columns
--   3. cte_filter_anomalies    → Exclude CANCELED + SUSPECTED_FRAUD orders
--   4. cte_guest_isolation     → Flag NULL Customer IDs as 'Guest_Checkout'
--   5. cte_order_level         → Aggregate line items to order-level totals
--   6. cte_purchase_velocity   → LAG()/LEAD() window functions for inter-purchase gaps
--   7. cte_dynamic_cohorts     → Seasonal acquisition cohort assignment
--   8. Final SELECT            → GROUP BY customer → RFM matrix
--
-- BG/NBD Model Conventions (lifetimes library compatibility):
--   frequency      = number of REPEAT purchases (total unique orders − 1)
--   recency        = days between first and last purchase
--   T              = days from first purchase to calibration cutoff
--   monetary_value = mean order-level sales for repeat transactions only
--                    (excludes the initial acquisition purchase)
-- =============================================================================


-- Drop existing views to allow clean re-creation
DROP MATERIALIZED VIEW IF EXISTS mv_rfm_matrix CASCADE;
DROP VIEW IF EXISTS v_guest_revenue CASCADE;


-- =============================================================================
-- MATERIALIZED VIEW: mv_rfm_matrix
-- The customer-level RFM matrix driving BG/NBD and Gamma-Gamma models.
-- =============================================================================
CREATE MATERIALIZED VIEW mv_rfm_matrix AS

WITH
-- =========================================================================
-- CTE 1: cte_date_boundaries
-- =========================================================================
-- Dynamically determine the calibration/holdout split from the data itself.
-- Calibration window: all data BEFORE the final 6 months.
-- Holdout window:     the final 6 months (used for validation in Phase 2).
-- =========================================================================
cte_date_boundaries AS (
    SELECT
        MIN(parsed_date)                         AS observation_start,
        MAX(parsed_date)                         AS observation_end,
        MAX(parsed_date) - INTERVAL '6 months'   AS calibration_end
    FROM (
        -- Parse the raw TEXT timestamp to DATE in a subquery.
        -- Format in CSV: 'M/DD/YYYY HH:MI' (e.g., '1/16/2018 11:45').
        -- SPLIT_PART extracts just the date portion before the space,
        -- making this robust against time-format variations (HH:MI vs HH:MI:SS).
        SELECT TO_DATE(
            SPLIT_PART(order_date_raw, ' ', 1),
            'MM/DD/YYYY'
        ) AS parsed_date
        FROM supply_chain_raw
        WHERE order_date_raw IS NOT NULL
          AND order_date_raw != 'nan'
    ) date_parse
),


-- =========================================================================
-- CTE 2: cte_clean_dates
-- =========================================================================
-- Cast the messy TEXT timestamps into standardized DATE values.
-- Select only the columns required by downstream CTEs to avoid carrying
-- dead-weight through the pipeline.
-- =========================================================================
cte_clean_dates AS (
    SELECT
        raw.customer_id,
        raw.order_id,
        TO_DATE(
            SPLIT_PART(raw.order_date_raw, ' ', 1),
            'MM/DD/YYYY'
        )                                    AS order_date,
        raw.order_status,
        raw.sales,
        raw.order_item_total,
        bounds.calibration_end,
        bounds.observation_start,
        bounds.observation_end
    FROM supply_chain_raw raw
    CROSS JOIN cte_date_boundaries bounds
    WHERE raw.order_date_raw IS NOT NULL
      AND raw.order_date_raw != 'nan'
),


-- =========================================================================
-- CTE 3: cte_filter_anomalies
-- =========================================================================
-- Sequentially filter out records with non-valid order statuses.
-- CANCELED and SUSPECTED_FRAUD orders would artificially inflate customer
-- value metrics and distort churn predictions.
--
-- Filtering BEFORE guest isolation avoids tagging guest rows that will
-- be excluded anyway — a minor but deliberate optimization.
-- =========================================================================
cte_filter_anomalies AS (
    SELECT *
    FROM cte_clean_dates
    WHERE order_status NOT IN ('CANCELED', 'SUSPECTED_FRAUD')
),


-- =========================================================================
-- CTE 4: cte_guest_isolation
-- =========================================================================
-- Handle NULL Customer IDs by grouping them into a 'Guest_Checkout' bucket.
-- Their revenue is preserved for macro-level reporting (v_guest_revenue)
-- but they are excluded from the predictive RFM matrix via the is_guest flag.
--
-- NOTE: customer_id is originally numeric. We cast to TEXT to COALESCE
-- with the 'Guest_Checkout' string literal. This is intentional.
-- =========================================================================
cte_guest_isolation AS (
    SELECT
        COALESCE(customer_id::TEXT, 'Guest_Checkout')  AS customer_id_clean,
        CASE
            WHEN customer_id IS NULL THEN TRUE
            ELSE FALSE
        END                                            AS is_guest,
        order_id,
        order_date,
        order_status,
        sales,
        order_item_total,
        calibration_end,
        observation_start,
        observation_end
    FROM cte_filter_anomalies
),


-- =========================================================================
-- CTE 5: cte_order_level
-- =========================================================================
-- Aggregate line items to order-level totals.
-- The raw data has one row per ORDER ITEM. A single order can contain
-- multiple line items. For RFM / BG/NBD modeling, "frequency" counts
-- distinct orders, not line items. We aggregate here to avoid double-
-- counting in velocity and final aggregation.
--
-- CROSS-CHECK: order_sales (from "Sales") vs. order_total_crosscheck
-- (from "Order Item Total") are both computed so Phase 1 validation
-- queries can verify alignment.
-- =========================================================================
cte_order_level AS (
    SELECT
        customer_id_clean,
        is_guest,
        order_id,
        order_date,
        SUM(sales)             AS order_sales,
        SUM(order_item_total)  AS order_total_crosscheck,
        calibration_end,
        observation_start,
        observation_end
    FROM cte_guest_isolation
    GROUP BY
        customer_id_clean,
        is_guest,
        order_id,
        order_date,
        calibration_end,
        observation_start,
        observation_end
),


-- =========================================================================
-- CTE 6: cte_purchase_velocity
-- =========================================================================
-- Implement window functions (LAG and LEAD) partitioned by customer and
-- ordered by purchase date to calculate inter-purchase day gaps.
--
--   days_since_prev  = gap (days) from the PREVIOUS order to this one
--   days_until_next  = gap (days) from this order to the NEXT one
--   order_sequence   = chronological rank of this order for the customer
--   recency_rank     = reverse chronological rank (1 = most recent order)
--
-- These metrics feed the velocity trend calculation in the final aggregation.
-- =========================================================================
cte_purchase_velocity AS (
    SELECT
        customer_id_clean,
        is_guest,
        order_id,
        order_date,
        order_sales,
        order_total_crosscheck,
        calibration_end,
        observation_start,
        observation_end,

        -- Previous order date and gap
        LAG(order_date) OVER w_cust              AS prev_order_date,
        order_date - LAG(order_date) OVER w_cust  AS days_since_prev,

        -- Next order date and gap
        LEAD(order_date) OVER w_cust              AS next_order_date,
        LEAD(order_date) OVER w_cust - order_date AS days_until_next,

        -- Chronological position of this order
        ROW_NUMBER() OVER w_cust                  AS order_sequence,

        -- Reverse rank: 1 = most recent order (used to extract latest gap)
        ROW_NUMBER() OVER (
            PARTITION BY customer_id_clean
            ORDER BY order_date DESC
        )                                         AS recency_rank

    FROM cte_order_level
    WINDOW w_cust AS (PARTITION BY customer_id_clean ORDER BY order_date)
),


-- =========================================================================
-- CTE 7: cte_dynamic_cohorts
-- =========================================================================
-- Assign each customer to a seasonal acquisition cohort based on the
-- MONTH of their FIRST purchase (not each individual transaction date).
--
-- Cohort definitions:
--   Q1_New_Year       → Jan–Mar (post-holiday momentum)
--   Q2_Spring         → Apr–Jun (off-season baseline)
--   Q3_Back_to_School → Jul–Sep (seasonal demand ramp)
--   Q4_Holiday_Rush   → Oct–Dec (peak seasonal spending)
--
-- The first_order_date window function avoids a self-join.
-- =========================================================================
cte_dynamic_cohorts AS (
    SELECT
        *,
        MIN(order_date) OVER (PARTITION BY customer_id_clean)  AS first_order_date,

        CASE
            WHEN EXTRACT(MONTH FROM
                MIN(order_date) OVER (PARTITION BY customer_id_clean)
            ) IN (1, 2, 3)    THEN 'Q1_New_Year'

            WHEN EXTRACT(MONTH FROM
                MIN(order_date) OVER (PARTITION BY customer_id_clean)
            ) IN (4, 5, 6)    THEN 'Q2_Spring'

            WHEN EXTRACT(MONTH FROM
                MIN(order_date) OVER (PARTITION BY customer_id_clean)
            ) IN (7, 8, 9)    THEN 'Q3_Back_to_School'

            WHEN EXTRACT(MONTH FROM
                MIN(order_date) OVER (PARTITION BY customer_id_clean)
            ) IN (10, 11, 12) THEN 'Q4_Holiday_Rush'
        END AS acquisition_cohort

    FROM cte_purchase_velocity
)


-- =========================================================================
-- FINAL AGGREGATION: The RFM Matrix
-- =========================================================================
-- Group the enriched, cleansed data at the customer level to produce the
-- exact dimensions required by the BG/NBD and Gamma-Gamma Python models.
--
-- Only orders within the CALIBRATION window (before the holdout cutoff)
-- are included. The holdout period is reserved for Phase 2 validation.
--
-- VELOCITY TREND logic:
--   latest_purchase_gap = days_since_prev for the customer's most recent order
--   avg_purchase_gap    = mean of all inter-purchase gaps
--   velocity_ratio      = latest_gap / avg_gap
--                          < 1.0 → buying cycle is ACCELERATING
--                          > 1.0 → buying cycle is DECELERATING
--                          = 1.0 → STABLE
-- =========================================================================
SELECT
    -- Identifiers
    customer_id_clean                                        AS customer_id,
    is_guest,
    acquisition_cohort,

    -- Observation window metadata
    MIN(first_order_date)                                    AS first_order_date,
    MAX(order_date)                                          AS last_order_date,
    MIN(calibration_end)::DATE                               AS calibration_end_date,
    MIN(observation_start)                                   AS observation_start,
    MIN(observation_end)                                     AS observation_end,

    -- ---------------------------------------------------------------
    -- R: Recency (days between first and last purchase)
    -- BG/NBD convention: time from first to last observed purchase
    -- ---------------------------------------------------------------
    (MAX(order_date) - MIN(first_order_date))::INT           AS recency,

    -- ---------------------------------------------------------------
    -- F: Frequency (count of REPEAT purchases, i.e., total orders − 1)
    -- A customer with only 1 order has frequency = 0.
    -- ---------------------------------------------------------------
    COUNT(DISTINCT order_id) - 1                             AS frequency,

    -- ---------------------------------------------------------------
    -- T: Tenure (days from first purchase to calibration cutoff)
    -- This is the customer's total observable lifespan.
    -- ---------------------------------------------------------------
    (MIN(calibration_end)::DATE - MIN(first_order_date))::INT  AS T,

    -- ---------------------------------------------------------------
    -- M: Monetary Value — PRIMARY (from "Sales" column)
    -- Average order-level sales for REPEAT transactions only.
    -- Excludes the first purchase per BG/NBD / Gamma-Gamma convention.
    -- For customers with frequency = 0, this will be NULL.
    -- ---------------------------------------------------------------
    AVG(
        CASE WHEN order_sequence > 1 THEN order_sales END
    )                                                        AS monetary_value,

    -- ---------------------------------------------------------------
    -- M: Monetary Value — CROSS-CHECK (from "Order Item Total" column)
    -- Used purely for validation in Phase 1 to ensure aggregated sales
    -- align with adjusted totals. NOT used for modeling.
    -- ---------------------------------------------------------------
    AVG(
        CASE WHEN order_sequence > 1 THEN order_total_crosscheck END
    )                                                        AS monetary_value_crosscheck,

    -- ---------------------------------------------------------------
    -- Total revenue (all orders, including first — for macro reporting)
    -- ---------------------------------------------------------------
    SUM(order_sales)                                         AS total_revenue,
    COUNT(DISTINCT order_id)                                 AS total_orders,

    -- ---------------------------------------------------------------
    -- Velocity metrics
    -- ---------------------------------------------------------------
    AVG(days_since_prev)                                     AS avg_days_between_purchases,

    -- Latest gap: days_since_prev for the customer's most recent order
    MAX(CASE WHEN recency_rank = 1 THEN days_since_prev END) AS latest_purchase_gap_days,

    -- Velocity ratio: latest_gap / avg_gap
    -- Values < 1 indicate accelerating purchase frequency.
    -- Values > 1 indicate decelerating purchase frequency.
    -- NULL for single-purchase customers.
    ROUND(
        MAX(CASE WHEN recency_rank = 1 THEN days_since_prev END)::NUMERIC
        / NULLIF(AVG(days_since_prev), 0),
        3
    )                                                        AS velocity_ratio,

    -- Categorical velocity trend label
    CASE
        WHEN COUNT(DISTINCT order_id) <= 1
            THEN 'Single_Purchase'
        WHEN MAX(CASE WHEN recency_rank = 1 THEN days_since_prev END)
             < AVG(days_since_prev) * 0.8
            THEN 'Accelerating'
        WHEN MAX(CASE WHEN recency_rank = 1 THEN days_since_prev END)
             > AVG(days_since_prev) * 1.2
            THEN 'Decelerating'
        ELSE 'Stable'
    END                                                      AS velocity_trend

FROM cte_dynamic_cohorts

-- *** CALIBRATION WINDOW FILTER ***
-- Only include orders placed BEFORE the holdout cutoff.
WHERE order_date <= calibration_end::DATE

GROUP BY
    customer_id_clean,
    is_guest,
    acquisition_cohort

ORDER BY total_revenue DESC

WITH DATA;


-- =============================================================================
-- INDEX: Accelerate downstream queries on the materialized view
-- =============================================================================
CREATE INDEX IF NOT EXISTS idx_rfm_customer_id
    ON mv_rfm_matrix (customer_id);

CREATE INDEX IF NOT EXISTS idx_rfm_cohort
    ON mv_rfm_matrix (acquisition_cohort);

CREATE INDEX IF NOT EXISTS idx_rfm_frequency
    ON mv_rfm_matrix (frequency);

CREATE INDEX IF NOT EXISTS idx_rfm_is_guest
    ON mv_rfm_matrix (is_guest);


-- =============================================================================
-- VIEW: v_guest_revenue
-- =============================================================================
-- Macro-level aggregate for guest checkout revenue.
-- Preserved for reporting but excluded from predictive models.
-- =============================================================================
CREATE VIEW v_guest_revenue AS
SELECT
    COUNT(*)                    AS guest_order_count,
    SUM(total_revenue)          AS guest_total_revenue,
    AVG(total_revenue)          AS guest_avg_revenue,
    MIN(first_order_date)       AS guest_first_seen,
    MAX(last_order_date)        AS guest_last_seen
FROM mv_rfm_matrix
WHERE is_guest = TRUE;


-- =============================================================================
-- SUMMARY: Print pipeline results
-- =============================================================================
-- Run these after creating the materialized view to verify output.

-- Total customers in the RFM matrix
SELECT
    'Total Customers'       AS metric,
    COUNT(*)::TEXT           AS value
FROM mv_rfm_matrix
UNION ALL
SELECT
    'Non-Guest Customers',
    COUNT(*)::TEXT
FROM mv_rfm_matrix WHERE is_guest = FALSE
UNION ALL
SELECT
    'Guest Buckets',
    COUNT(*)::TEXT
FROM mv_rfm_matrix WHERE is_guest = TRUE
UNION ALL
SELECT
    'Calibration End Date',
    (SELECT DISTINCT calibration_end_date::TEXT FROM mv_rfm_matrix LIMIT 1);

-- Cohort distribution
SELECT
    acquisition_cohort,
    COUNT(*)               AS customer_count,
    AVG(frequency)         AS avg_frequency,
    AVG(recency)           AS avg_recency_days,
    AVG(monetary_value)    AS avg_monetary_value,
    AVG(T)                 AS avg_tenure_days
FROM mv_rfm_matrix
WHERE is_guest = FALSE
GROUP BY acquisition_cohort
ORDER BY acquisition_cohort;

# DataCo Smart Supply Chain Dataset

## Overview

This project uses the **DataCo Smart Supply Chain & E-Commerce Dataset** published on
[Mendeley Data](https://data.mendeley.com/datasets/8gx2fvg2k6/5).

> ⚠️ **The raw data files are NOT included in this repository** due to file size (~96 MB).
> You must download them separately before running any scripts.

---

## Download Instructions

1. Go to the Mendeley Data page:
   **[https://data.mendeley.com/datasets/8gx2fvg2k6/5](https://data.mendeley.com/datasets/8gx2fvg2k6/5)**

2. Click **"Download All"** or download the file named:
   ```
   DataCoSupplyChainDataset.csv
   ```

3. Place the downloaded file in the `outputs/` directory of this project:
   ```
   predictive-clv-survival-analysis/
   └── outputs/
       └── DataCoSupplyChainDataset.csv   ← place it here
   ```

4. You are then ready to run the pipeline scripts in order:
   ```bash
   # Step 1: Load the raw dataset into PostgreSQL
   python scripts/load_dataset.py --password YOUR_PG_PASSWORD

   # Step 2: Run the RFM SQL pipeline (in psql or pgAdmin)
   # Execute: sql/01_rfm_pipeline.sql

   # Step 3: Run survival analysis
   python scripts/03_survival_analysis.py --password YOUR_PG_PASSWORD

   # Step 4: Run predictive CLV modeling
   python scripts/04_predictive_clv.py --password YOUR_PG_PASSWORD
   ```

---

## Dataset Schema Summary

| Field | Description |
|---|---|
| `Customer Id` | Unique customer identifier |
| `Customer Segment` | Consumer / Corporate / Home Office |
| `order date (DateOrders)` | Date order was placed |
| `Order Status` | COMPLETE, PENDING, CANCELED, SUSPECTED_FRAUD, etc. |
| `Sales per customer` | Total sales attributed to this customer |
| `Benefit per order` | Gross profit per order line |
| `Days for shipping (real)` | Actual fulfillment days |
| `Order Region` | World region of destination |
| `Shipping Mode` | Standard / First / Second Class / Same Day |

For the full 53-field schema, see [`DescriptionDataCoSupplyChain.csv`](../DescriptionDataCoSupplyChain.csv).

---

## Citation

> Constante, F., Silva, F., & Pereira, A. (2019). *DataCo Smart Supply Chain for Big Data Analysis*.
> Mendeley Data, V5. [https://doi.org/10.17632/8gx2fvg2k6.5](https://doi.org/10.17632/8gx2fvg2k6.5)

# Contributing to predictive-clv-survival-analysis

Thank you for your interest in contributing! This project is primarily a portfolio demonstration, but pull requests for improvements are welcome.

---

## How to Get Started

### 1. Fork & Clone

```bash
git clone https://github.com/YOUR_USERNAME/predictive-clv-survival-analysis.git
cd predictive-clv-survival-analysis
```

### 2. Set Up the Python Environment

```bash
# Create a virtual environment
python -m venv .venv

# Activate it (Windows)
.venv\Scripts\activate

# Install dependencies
pip install -r requirements.txt
```

### 3. Set Up PostgreSQL

- Install PostgreSQL 14+ locally.
- Create a database named `customer_clv`.
- Follow the data download instructions in [`data/README.md`](data/README.md).
- Run the SQL pipeline: `sql/01_rfm_pipeline.sql`.

---

## Project Structure

```
predictive-clv-survival-analysis/
│
├── assets/                  # Images, dashboard screenshots
├── data/                    # Data download instructions (no raw files committed)
├── dashboard/               # HTML/CSS/JS interactive dashboard
├── outputs/                 # Generated CSVs and plot images (gitignored for large files)
├── scripts/                 # Python modeling scripts (run in numbered order)
│   ├── load_dataset.py
│   ├── 03_survival_analysis.py
│   └── 04_predictive_clv.py
├── sql/                     # PostgreSQL CTE pipeline and validation queries
│   ├── 01_rfm_pipeline.sql
│   └── 02_validation_queries.sql
├── .gitignore
├── CONTRIBUTING.md
├── LICENSE
├── README.md
└── requirements.txt
```

---

## Contribution Guidelines

### What is Welcome
- Bug fixes in Python scripts or SQL queries.
- Additional visualizations or dashboard enhancements.
- Improved documentation and code comments.
- Alternative modeling approaches (e.g., Pareto/NBD, deep learning CLV).

### Code Style
- **Python:** Follow PEP 8. Use descriptive variable names.
- **SQL:** Use CTEs with clear, commented step names. Avoid subqueries in favor of sequential CTEs.
- **Commits:** Use conventional commit messages: `fix:`, `feat:`, `docs:`, `refactor:`.

### Pull Request Process
1. Create a new branch: `git checkout -b feat/your-feature-name`
2. Commit your changes with a clear message.
3. Open a Pull Request against `main` with a clear description of what and why.

---

## Questions?

Open an Issue and tag it with the appropriate label (`bug`, `question`, `enhancement`).

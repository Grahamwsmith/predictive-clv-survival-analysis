// ============================================================================
//  script.js — Pulse Analytics Dashboard
//  Reads predicted_clv_output.csv and renders:
//    1. KPI cards
//    2. Customer Value Matrix scatter plot (coloured by retention_score)
//    3. Retention Decay Curve — empirical bin counts by days_since_last_order
//       overlaid with the theoretical exponential decay function
// ============================================================================

Chart.defaults.color = '#94a3b8';
Chart.defaults.font.family = 'Inter';
Chart.defaults.scale.grid.color = 'rgba(255, 255, 255, 0.05)';

// Decay model constants (must match 04_predictive_clv.py)
const DECAY_HALF_LIFE = 270; // days

document.addEventListener('DOMContentLoaded', () => {
    loadData();
});

function loadData() {
    Papa.parse('../outputs/predicted_clv_output.csv', {
        download: true,
        header: true,
        dynamicTyping: true,
        complete: function(results) {
            processData(results.data);
        },
        error: function(error) {
            console.error("Error loading CSV: ", error);
            alert("Could not load CSV data. Make sure you are running the dashboard via launch_dashboard.py");
        }
    });
}

function processData(data) {
    // Filter out empty rows, coerce all numeric fields
    const validData = data
        .filter(row => row.customer_id !== null && row.customer_id !== undefined)
        .map(row => ({
            ...row,
            retention_score:       parseFloat(row.retention_score),
            days_since_last_order: parseFloat(row.days_since_last_order),
            predicted_6m_clv:      parseFloat(row.predicted_6m_clv),
            expected_6m_purchases: parseFloat(row.expected_6m_purchases),
            probability_alive:     parseFloat(row.probability_alive),
        }))
        .filter(row => !isNaN(row.retention_score));

    // ── KPI Calculations ──────────────────────────────────────────────────
    const totalCustomers   = validData.length;
    let totalClv           = 0;
    let totalRetention     = 0;
    let highRiskCount      = 0;

    // Decay chart: bin customers into 30-day buckets
    const BIN_SIZE     = 30;
    const NUM_BINS     = 35;  // 0 to 1050+ days
    const decayCounts  = Array(NUM_BINS).fill(0);

    const scatterData = [];

    validData.forEach(row => {
        const retScore  = row.retention_score;
        const clv       = row.predicted_6m_clv;
        const purchases = row.expected_6m_purchases;
        const daysSince = row.days_since_last_order;

        if (typeof clv === 'number' && typeof retScore === 'number') {
            totalClv       += clv;
            totalRetention += retScore;

            if (retScore < 0.5) highRiskCount++;

            // Colour by retention score: green (loyal) -> amber -> red (at-risk)
            let color;
            if      (retScore > 0.75) color = 'rgba(16, 185, 129, 0.65)';
            else if (retScore > 0.50) color = 'rgba(245, 158, 11, 0.65)';
            else if (retScore > 0.25) color = 'rgba(251, 113, 52, 0.65)';
            else                      color = 'rgba(239, 68, 68, 0.65)';

            scatterData.push({
                x: purchases,
                y: clv,
                prob: retScore,
                backgroundColor: color,
                customerId: row.customer_id
            });

            // Bin for decay chart
            if (typeof daysSince === 'number' && daysSince >= 0) {
                const binIdx = Math.min(Math.floor(daysSince / BIN_SIZE), NUM_BINS - 1);
                decayCounts[binIdx]++;
            }
        }
    });

    // ── Populate KPIs ──────────────────────────────────────────────────────
    document.getElementById('kpi-total').innerText = totalCustomers.toLocaleString();
    if (totalCustomers > 0) {
        document.getElementById('kpi-avg-clv').innerText =
            '$' + (totalClv / totalCustomers).toFixed(2);

        const avgRetention = totalRetention / totalCustomers;
        document.getElementById('kpi-avg-retention').innerText =
            (avgRetention * 100).toFixed(1) + '%';

        document.getElementById('kpi-high-risk').innerText =
            highRiskCount.toLocaleString();
    }

    renderScatterChart(scatterData);
    renderDecayChart(decayCounts, BIN_SIZE, NUM_BINS, totalCustomers);
}

// ── Chart 1: Customer Value Matrix ────────────────────────────────────────────
function renderScatterChart(scatterPoints) {
    const ctx = document.getElementById('scatterChart').getContext('2d');

    // Draw high-risk points on top
    scatterPoints.sort((a, b) => b.prob - a.prob);

    new Chart(ctx, {
        type: 'scatter',
        data: {
            datasets: [{
                label: 'Customers',
                data: scatterPoints,
                backgroundColor: scatterPoints.map(p => p.backgroundColor),
                pointRadius: 4,
                pointHoverRadius: 7,
                borderWidth: 0
            }]
        },
        options: {
            responsive: true,
            maintainAspectRatio: false,
            plugins: {
                legend: { display: false },
                tooltip: {
                    backgroundColor: 'rgba(15, 23, 42, 0.95)',
                    titleColor: '#fff',
                    bodyColor: '#cbd5e1',
                    borderColor: 'rgba(255,255,255,0.1)',
                    borderWidth: 1,
                    padding: 12,
                    callbacks: {
                        label: function(context) {
                            const pt = context.raw;
                            return [
                                `Customer ID: ${pt.customerId}`,
                                `Expected Purchases: ${pt.x.toFixed(2)}`,
                                `Expected CLV: $${pt.y.toFixed(2)}`,
                                `Decay Retention Score: ${(pt.prob * 100).toFixed(1)}%`
                            ];
                        }
                    }
                }
            },
            scales: {
                x: {
                    title: { display: true, text: 'Expected Purchases (Next 6M)', color: '#94a3b8' },
                    grid: { color: 'rgba(255,255,255,0.04)' }
                },
                y: {
                    title: { display: true, text: 'Expected CLV ($)', color: '#94a3b8' },
                    grid: { color: 'rgba(255,255,255,0.04)' },
                    beginAtZero: true
                }
            }
        }
    });
}

// ── Chart 2: Retention Decay Curve ────────────────────────────────────────────
// Shows:
//   - Bars:  actual customer count per 30-day bucket (right axis)
//   - Line:  theoretical exponential decay P = exp(-ln2/half_life * t) (left axis, 0-1)
function renderDecayChart(binCounts, binSize, numBins, totalCustomers) {
    const ctx = document.getElementById('decayChart').getContext('2d');

    // X-axis labels: midpoint of each bin in days
    const labels = Array.from({ length: numBins }, (_, i) =>
        `${i * binSize}d`
    );

    // Theoretical decay curve (proportion of customers expected active at each bin midpoint)
    const decayLambda = Math.log(2) / DECAY_HALF_LIFE;
    const theoreticalCurve = Array.from({ length: numBins }, (_, i) => {
        const midpoint = (i + 0.5) * binSize;
        return parseFloat(Math.exp(-decayLambda * midpoint).toFixed(4));
    });

    // Normalise bar counts so they overlay naturally against the 0-1 decay axis
    const maxCount = Math.max(...binCounts);

    // Bar gradient
    const barGrad = ctx.createLinearGradient(0, 0, 0, 400);
    barGrad.addColorStop(0, 'rgba(14, 165, 233, 0.7)');
    barGrad.addColorStop(1, 'rgba(14, 165, 233, 0.15)');

    new Chart(ctx, {
        type: 'bar',
        data: {
            labels: labels,
            datasets: [
                {
                    // Normalised bar heights sit on the 0-1 axis alongside the decay line
                    type: 'bar',
                    label: 'Customer Count (normalised)',
                    data: binCounts.map(c => maxCount > 0 ? c / maxCount : 0),
                    backgroundColor: barGrad,
                    borderRadius: 3,
                    borderWidth: 0,
                    yAxisID: 'y',
                    order: 2
                },
                {
                    type: 'line',
                    label: 'Theoretical Decay P(t)',
                    data: theoreticalCurve,
                    borderColor: '#FF3366',
                    backgroundColor: 'rgba(255, 51, 102, 0.08)',
                    borderWidth: 2.5,
                    pointRadius: 0,
                    fill: true,
                    tension: 0.4,
                    yAxisID: 'y',
                    order: 1
                }
            ]
        },
        options: {
            responsive: true,
            maintainAspectRatio: false,
            interaction: { mode: 'index', intersect: false },
            plugins: {
                legend: {
                    display: true,
                    position: 'top',
                    labels: {
                        usePointStyle: true,
                        pointStyle: 'circle',
                        padding: 16,
                        color: '#94a3b8',
                        font: { size: 11 }
                    }
                },
                tooltip: {
                    backgroundColor: 'rgba(15, 23, 42, 0.95)',
                    titleColor: '#fff',
                    bodyColor: '#cbd5e1',
                    borderColor: 'rgba(255,255,255,0.08)',
                    borderWidth: 1,
                    padding: 12,
                    callbacks: {
                        title: (items) => `Days since last order: ${items[0].label}`,
                        label: function(context) {
                            if (context.datasetIndex === 0) {
                                const rawCount = binCounts[context.dataIndex];
                                return `  Customers: ${rawCount.toLocaleString()}`;
                            } else {
                                return `  Decay score: ${(context.raw * 100).toFixed(1)}%`;
                            }
                        }
                    }
                }
            },
            scales: {
                x: {
                    title: { display: true, text: 'Days Since Last Order', color: '#94a3b8' },
                    ticks: {
                        maxTicksLimit: 12,
                        color: '#64748b'
                    },
                    grid: { display: false }
                },
                y: {
                    min: 0,
                    max: 1,
                    title: { display: true, text: 'Retention Score / Normalised Count', color: '#94a3b8' },
                    grid: { color: 'rgba(255,255,255,0.04)' },
                    ticks: {
                        callback: v => (v * 100).toFixed(0) + '%'
                    }
                }
            }
        }
    });
}

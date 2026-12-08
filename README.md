# Urban Mobility $\text{CO}_2$ Disclosure DCE: Design Audit, Power Analysis & Silicon-Sampling Pilot

[![R](https://img.shields.io/badge/R-4.2%2B-276DC3.svg)](https://www.r-project.org/)
[![Python](https://img.shields.io/badge/Python-3.9%2B-blue.svg)](https://www.python.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

**Author:** Qian LUO (First Author)  
**Affiliation:** M.Sc. in Public Policy and Environmental Economics, Université de Montpellier  
**Associated Study:** *"Speed, budget, or carbon footprint? University students' preferences for $\text{CO}_2$ emission information in daily urban mobility: a discrete choice experiment"* (Fall 2026, Ongoing)

---

## 1. Purpose

Before fielding a stated-preference survey on university campuses, rigorous experimental economics requires auditing the choice design mathematically and verifying statistical power. This repository provides a self-contained **pre-fielding validation toolkit** for our unlabeled 16-card Discrete Choice Experiment (DCE) calibrated to official French **ADEME Base Empreinte®** emission factors (5 km urban trip: 21.5 g $\text{CO}_2$e tramway vs. 710 g $\text{CO}_2$e solo thermal car):

1. **Mathematical Design Audit (`src/r/01_design_audit_and_power.R`)**: Checks attribute-level balance across blocks, full column rank, strict dominance violations across all 16 cards, and analytical MNL D-error.
2. **Monte Carlo Power Curve & Conditional Logit Parameter Recovery**: Evaluates minimum required survey sample sizes ($N = 80 \dots 320$) under calibrated Random Utility Maximization (RUM) priors and estimates Conditional Logit (`survival::clogit`) with Krinsky–Robb 95% confidence intervals for marginal Willingness to Pay (WTP) and Value of Travel Time (VOT).
3. **Drop-In LLM Silicon-Sampling Harness (`src/python/02_llm_silicon_pilot.py`)**: Zero-dependency Python interface for running structured LLM persona pilots on the exact same 16 cards, exporting choice CSVs in the identical schema consumed by the R econometric script.

> **Transparency Note:** All econometric estimates in this pre-fielding release are generated from calibrated synthetic RUM simulations (`data/synthetic_pilot_N240.csv`) to validate design efficiency and sample-size power prior to human survey deployment.

---

## 2. Key Pre-Fielding Audit Results

- **Design Integrity (`data/choice_cards_16.csv`)**: Full rank (`6/6`), **0 strict dominance violations across all 16 choice cards**, balanced CO₂ levels across both 8-card blocks (`5–6` appearances per level per block), analytical D-error = `0.1765` (zero priors) / `0.5430` (calibrated priors).
- **Sample-Size Power Requirements (80 Monte Carlo replications per $N$, $\alpha = 0.05$)**:

| Survey Sample Size ($N$) | H1a: Numerical $\text{CO}_2 > 0$ | H1b: Eco-Label A $> 0$ | H2: Eco-Label $>$ Numerical | H4: Awareness Interaction |
| :---: | :---: | :---: | :---: | :---: |
| 80 | 62.5% | 100.0% | 78.8% | 36.3% |
| 120 | 80.0% | 100.0% | 92.5% | 57.5% |
| 160 | 96.3% | 100.0% | 96.3% | 63.8% |
| **240** | **100.0%** | **100.0%** | **100.0%** | **87.5%** |
| 320 | 100.0% | 100.0% | 100.0% | 95.0% |

*Takeaway:* $N \ge 120$ achieves $\ge 80\%$ power for main disclosure and visual framing effects (H1 & H2), while **$N \ge 240$** is required to reliably detect awareness heterogeneity (H4) at $> 85\%$ power.

<p align="center">
  <img src="figures/01_design_balance_and_power.png" width="52%" alt="Attribute Balance and Monte Carlo Power Curve" />
  <img src="figures/02_wtp_recovery_and_heterogeneity.png" width="46%" alt="WTP Parameter Recovery and Awareness Heterogeneity" />
</p>

---

## 3. Quick Start

```bash
# 1. Run design audit, Monte Carlo power curve & Conditional Logit WTP recovery
Rscript src/r/01_design_audit_and_power.R

# 2. Validate LLM silicon-sampling prompt harness (no API key needed for dry-run)
python3 src/python/02_llm_silicon_pilot.py --n-personas 10 --dry-run

# 3. Optional: Run live LLM silicon pilot against any OpenAI-compatible API
# export LLM_API_KEY="your_key"
# python3 src/python/02_llm_silicon_pilot.py --n-personas 40
```

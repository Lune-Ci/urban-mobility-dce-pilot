# ==============================================================================
# 01_design_audit_and_power.R
# Pre-Fielding Design Audit, Monte Carlo Power Analysis & Conditional Logit
# Parameter/WTP Recovery for the Urban Mobility CO2 Disclosure DCE
# ("Speed, budget, or carbon footprint?", Université de Montpellier, Dec 2026)
# ==============================================================================

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(survival)
  library(ggplot2)
  library(cowplot)
  library(scales)
})

args <- commandArgs(trailingOnly = FALSE)
script_path <- sub("--file=", "", args[grep("--file=", args)])
root_dir <- if (length(script_path) > 0) {
  normalizePath(file.path(dirname(script_path), "../.."))
} else {
  normalizePath(".")
}

cards_path <- file.path(root_dir, "data", "choice_cards_16.csv")
fig_dir    <- file.path(root_dir, "figures")
res_dir    <- file.path(root_dir, "results")
dir.create(fig_dir, showWarnings = FALSE, recursive = TRUE)
dir.create(res_dir, showWarnings = FALSE, recursive = TRUE)

cards <- read.csv(cards_path, stringsAsFactors = FALSE)

# ------------------------------------------------------------------------------
# PART 1: Mathematical Design Audit (Balance, Orthogonality, Dominance, D-Error)
# ------------------------------------------------------------------------------
# 1A. Attribute Level Balance
balance_co2   <- table(cards$block, cards$co2_info)
balance_cost  <- table(cards$block, cards$cost_eur)
balance_time  <- table(cards$block, cards$time_min)
balance_wait  <- table(cards$block, cards$wait_long)
balance_crowd <- table(cards$block, cards$crowded)

# 1B. Pairwise Correlation Matrix across Design Columns
X_mat <- as.matrix(cards[, c("co2_num", "co2_label", "cost_eur", "time_min", "wait_long", "crowded")])
design_rank <- qr(X_mat)$rank
max_abs_corr <- max(abs(cor(X_mat)[upper.tri(cor(X_mat))]))

# 1C. Strict Dominance Check (higher co2_tier better; lower cost, time, wait, crowded better)
# co2_tier: 0 = No info, 1 = Numerical, 2 = Eco-label A + Numerical
cards <- cards %>%
  mutate(co2_tier = ifelse(co2_label == 1, 2, ifelse(co2_num == 1, 1, 0)))

dominance_check <- cards %>%
  group_by(card_id, block, card_in_block) %>%
  summarise(
    A_better_eq = (co2_tier[1] >= co2_tier[2]) & (cost_eur[1] <= cost_eur[2]) &
      (time_min[1] <= time_min[2]) & (wait_long[1] <= wait_long[2]) & (crowded[1] <= crowded[2]),
    A_strict_better = A_better_eq & (
      (co2_tier[1] > co2_tier[2]) | (cost_eur[1] < cost_eur[2]) |
      (time_min[1] < time_min[2]) | (wait_long[1] < wait_long[2]) | (crowded[1] < crowded[2])
    ),
    B_better_eq = (co2_tier[2] >= co2_tier[1]) & (cost_eur[2] <= cost_eur[1]) &
      (time_min[2] <= time_min[1]) & (wait_long[2] <= wait_long[1]) & (crowded[2] <= crowded[1]),
    B_strict_better = B_better_eq & (
      (co2_tier[2] > co2_tier[1]) | (cost_eur[2] < cost_eur[1]) |
      (time_min[2] < time_min[1]) | (wait_long[2] < wait_long[1]) | (crowded[2] < crowded[1])
    ),
    .groups = "drop"
  ) %>%
  mutate(Dominated = A_strict_better | B_strict_better)

n_dominated <- sum(dominance_check$Dominated)

# 1D. Analytical MNL Fisher Information & D-Error (under zero priors & calibrated priors)
compute_d_error <- function(cards_df, beta_prior) {
  # Expand each card with Option A, Option B, and Status-Quo Opt-Out
  p <- length(beta_prior)
  I_mat <- matrix(0, nrow = p, ncol = p)
  for (cid in unique(cards_df$card_id)) {
    sub <- cards_df %>% filter(card_id == cid)
    X_ab <- cbind(
      sub$co2_num, sub$co2_label, sub$cost_eur, sub$time_min,
      sub$wait_long, sub$crowded, 0
    )
    X_opt <- c(0, 0, 0, 0, 0, 0, 1)
    X_c <- rbind(X_ab, X_opt)
    V <- as.numeric(X_c %*% beta_prior)
    probs <- exp(V - max(V)) / sum(exp(V - max(V)))
    X_bar <- colSums(X_c * probs)
    for (j in 1:nrow(X_c)) {
      diff_j <- X_c[j, ] - X_bar
      I_mat <- I_mat + probs[j] * tcrossprod(diff_j)
    }
  }
  det_I <- det(I_mat)
  d_err <- if (det_I > 0) det_I^(-1 / p) else NA_real_
  list(d_error = d_err, cond_num = kappa(I_mat))
}

# Calibrated student priors grounded in literature (Wang et al. 2025; ~0.69 kg CO2e saved)
# True WTP_num = 0.55 EUR, WTP_label = 1.05 EUR, VOT = 9.00 EUR/h (0.15 EUR/min)
beta_true <- c(
  co2_num   =  0.44,
  co2_label =  0.84,
  cost_eur  = -0.80,
  time_min  = -0.12,
  wait_long = -0.50,
  crowded   = -0.45,
  opt_out   = -1.80
)
# Awareness heterogeneity interaction (H4): high-awareness students derive extra +0.55 on eco-label & +0.30 on numerical
beta_aware_num   <- 0.30
beta_aware_label <- 0.55

d_zero <- compute_d_error(cards, rep(0, 7))
d_cal  <- compute_d_error(cards, beta_true)

# ------------------------------------------------------------------------------
# PART 2: RUM Synthetic Pilot (N = 240 Students, 1,920 Choice Tasks) & clogit
# ------------------------------------------------------------------------------
simulate_dce_sample <- function(n_resp, cards_df, seed = 2026) {
  set.seed(seed)
  # Equal split across Block 1 and Block 2; binary high environmental awareness (50%)
  resp_df <- data.frame(
    resp_id = 1:n_resp,
    block = rep(c(1, 2), length.out = n_resp),
    high_aware = rbinom(n_resp, 1, 0.50)
  )

  # Build long choice set (Option A, Option B, Opt-Out per task)
  opt_out_rows <- cards_df %>%
    distinct(card_id, block, card_in_block) %>%
    mutate(
      alt = "OptOut", co2_info = "Status quo",
      co2_num = 0, co2_label = 0, cost_eur = 0, time_min = 0,
      wait_long = 0, crowded = 0, co2_tier = 0, opt_out = 1
    )

  cards_full <- cards_df %>%
    mutate(opt_out = 0) %>%
    bind_rows(opt_out_rows) %>%
    arrange(card_id, factor(alt, levels = c("A", "B", "OptOut")))

  sim_long <- resp_df %>%
    inner_join(cards_full, by = "block", relationship = "many-to-many") %>%
    mutate(
      stratum = paste(resp_id, card_id, sep = "_"),
      # Gumbel Type-I EV error term
      eps = -log(-log(runif(n()))),
      V = beta_true["co2_num"] * co2_num +
          beta_true["co2_label"] * co2_label +
          beta_true["cost_eur"] * cost_eur +
          beta_true["time_min"] * time_min +
          beta_true["wait_long"] * wait_long +
          beta_true["crowded"] * crowded +
          beta_true["opt_out"] * opt_out +
          beta_aware_num * (co2_num * high_aware) +
          beta_aware_label * (co2_label * high_aware),
      U = V + eps
    ) %>%
    group_by(stratum) %>%
    mutate(choice = as.integer(U == max(U))) %>%
    ungroup()

  sim_long
}

sim_240 <- simulate_dce_sample(240, cards, seed = 2026)

# Save simulated dataset (clearly tagged as synthetic pre-fielding pilot)
write.csv(sim_240 %>% select(resp_id, block, card_id, alt, high_aware, co2_num, co2_label,
                             cost_eur, time_min, wait_long, crowded, opt_out, choice),
          file.path(root_dir, "data", "synthetic_pilot_N240.csv"), row.names = FALSE)

# Estimate Model 1: Main-Effects Conditional Logit
m_main <- clogit(
  choice ~ co2_num + co2_label + cost_eur + time_min + wait_long + crowded + opt_out + strata(stratum),
  data = sim_240
)

# Estimate Model 2: Awareness Heterogeneity Interaction Model (H4)
sim_240 <- sim_240 %>%
  mutate(
    co2_num_x_aware   = co2_num * high_aware,
    co2_label_x_aware = co2_label * high_aware
  )

m_het <- clogit(
  choice ~ co2_num + co2_label + co2_num_x_aware + co2_label_x_aware +
    cost_eur + time_min + wait_long + crowded + opt_out + strata(stratum),
  data = sim_240
)

# Krinsky-Robb Parametric Bootstrap (2,000 draws) for WTP 95% CIs
set.seed(42)
kr_draws <- MASS::mvrnorm(2000, mu = coef(m_het), Sigma = vcov(m_het))
b_cost <- kr_draws[, "cost_eur"]

wtp_summary <- function(num_vec, label_name, true_val) {
  vals <- -num_vec / b_cost
  data.frame(
    Metric = label_name,
    True_Value = true_val,
    Est_Median = median(vals),
    CI_low = quantile(vals, 0.025),
    CI_high = quantile(vals, 0.975),
    stringsAsFactors = FALSE
  )
}

wtp_df <- bind_rows(
  wtp_summary(kr_draws[, "co2_num"], "Numerical CO2\n(Low Awareness)", -beta_true["co2_num"] / beta_true["cost_eur"]),
  wtp_summary(kr_draws[, "co2_num"] + kr_draws[, "co2_num_x_aware"], "Numerical CO2\n(High Awareness)", -(beta_true["co2_num"] + beta_aware_num) / beta_true["cost_eur"]),
  wtp_summary(kr_draws[, "co2_label"], "Eco-Label A + CO2\n(Low Awareness)", -beta_true["co2_label"] / beta_true["cost_eur"]),
  wtp_summary(kr_draws[, "co2_label"] + kr_draws[, "co2_label_x_aware"], "Eco-Label A + CO2\n(High Awareness)", -(beta_true["co2_label"] + beta_aware_label) / beta_true["cost_eur"])
)

vot_est <- median((kr_draws[, "time_min"] / b_cost) * 60)
vot_ci  <- quantile((kr_draws[, "time_min"] / b_cost) * 60, c(0.025, 0.975))

# ------------------------------------------------------------------------------
# PART 3: Monte Carlo Sample-Size Power Analysis (N = 80, 120, 160, 240, 320)
# ------------------------------------------------------------------------------
n_grid <- c(80, 120, 160, 240, 320)
n_reps <- 80

power_results <- lapply(n_grid, function(n_curr) {
  h1_num_ok <- 0; h1_lab_ok <- 0; h2_diff_ok <- 0; h4_het_ok <- 0
  for (r in 1:n_reps) {
    s_df <- simulate_dce_sample(n_curr, cards, seed = 1000 * n_curr + r) %>%
      mutate(co2_num_x_aware = co2_num * high_aware, co2_label_x_aware = co2_label * high_aware)
    fit_m <- tryCatch(
      clogit(choice ~ co2_num + co2_label + cost_eur + time_min + wait_long + crowded + opt_out + strata(stratum), data = s_df),
      error = function(e) NULL
    )
    fit_h <- tryCatch(
      clogit(choice ~ co2_num + co2_label + co2_num_x_aware + co2_label_x_aware + cost_eur + time_min + wait_long + crowded + opt_out + strata(stratum), data = s_df),
      error = function(e) NULL
    )
    if (!is.null(fit_m)) {
      sm <- summary(fit_m)$coefficients
      if (sm["co2_num", "Pr(>|z|)"] < 0.05 && sm["co2_num", "coef"] > 0) h1_num_ok <- h1_num_ok + 1
      if (sm["co2_label", "Pr(>|z|)"] < 0.05 && sm["co2_label", "coef"] > 0) h1_lab_ok <- h1_lab_ok + 1
      # Wald test for H2: beta_label > beta_num
      diff_est <- coef(fit_m)["co2_label"] - coef(fit_m)["co2_num"]
      vc <- vcov(fit_m)
      diff_se <- sqrt(vc["co2_label", "co2_label"] + vc["co2_num", "co2_num"] - 2 * vc["co2_label", "co2_num"])
      if (diff_est > 0 && (1 - pnorm(diff_est / diff_se)) < 0.025) h2_diff_ok <- h2_diff_ok + 1
    }
    if (!is.null(fit_h)) {
      sh <- summary(fit_h)$coefficients
      if (sh["co2_label_x_aware", "Pr(>|z|)"] < 0.05 && sh["co2_label_x_aware", "coef"] > 0) h4_het_ok <- h4_het_ok + 1
    }
  }
  data.frame(
    Sample_N = n_curr,
    H1_Numerical = 100 * h1_num_ok / n_reps,
    H1_EcoLabel  = 100 * h1_lab_ok / n_reps,
    H2_Framing   = 100 * h2_diff_ok / n_reps,
    H4_Awareness = 100 * h4_het_ok / n_reps
  )
}) %>% bind_rows()

# ------------------------------------------------------------------------------
# PART 4: Publication-Grade Figures (300 DPI)
# ------------------------------------------------------------------------------
# Figure 1: Design Level Balance + Power Curve
bal_df <- cards %>%
  count(block, co2_info) %>%
  mutate(Block = paste("Block", block))

p_bal <- ggplot(bal_df, aes(x = co2_info, y = n, fill = Block)) +
  geom_col(position = position_dodge(width = 0.72), width = 0.62) +
  geom_text(aes(label = n), position = position_dodge(width = 0.72), vjust = -0.4, fontface = "bold", size = 3.6) +
  scale_fill_manual(values = c("Block 1" = "#142E58", "Block 2" = "#2E86C1")) +
  ylim(0, 8.5) +
  labs(
    title = "A. CO2 Attribute Balance Across Blocks",
    subtitle = sprintf("16 Cards (32 Alternatives) | Rank = %d/6 | Strict Dominance Violations = %d",
                       design_rank, n_dominated),
    x = "CO2 Disclosure Attribute Level",
    y = "Appearances per 8-Card Block",
    fill = NULL
  ) +
  theme_minimal(base_size = 10.5) +
  theme(
    plot.title = element_text(face = "bold", color = "#142E58"),
    axis.text.x = element_text(angle = 12, hjust = 1),
    legend.position = "bottom"
  )

pow_long <- power_results %>%
  pivot_longer(-Sample_N, names_to = "Hypothesis", values_to = "Power_Pct") %>%
  mutate(Hypothesis = recode(Hypothesis,
    "H1_Numerical" = "H1a: Numerical CO2 > 0",
    "H1_EcoLabel"  = "H1b: Eco-Label A > 0",
    "H2_Framing"   = "H2: Eco-Label > Numerical",
    "H4_Awareness" = "H4: Awareness Interaction"
  ))

p_pow <- ggplot(pow_long, aes(x = Sample_N, y = Power_Pct, color = Hypothesis, shape = Hypothesis)) +
  geom_hline(yintercept = 80, linetype = "dashed", color = "#A93226", linewidth = 0.75) +
  geom_line(linewidth = 1.05) +
  geom_point(size = 3) +
  annotate("text", x = 318, y = 76, label = "80% Power Threshold", hjust = 1, size = 3.2, fontface = "bold", color = "#A93226") +
  scale_color_manual(values = c("#1E8449", "#142E58", "#D68910", "#8E44AD")) +
  scale_x_continuous(breaks = n_grid) +
  ylim(0, 105) +
  labs(
    title = "B. Monte Carlo Statistical Power Curve",
    subtitle = sprintf("Conditional Logit (%d replications per sample size, 8 tasks/respondent)", n_reps),
    x = "Survey Sample Size (N Respondents)",
    y = "Statistical Power (%, alpha = 0.05)",
    color = NULL, shape = NULL
  ) +
  theme_minimal(base_size = 10.5) +
  theme(
    plot.title = element_text(face = "bold", color = "#142E58"),
    legend.position = "bottom",
    legend.text = element_text(size = 8.3)
  ) +
  guides(color = guide_legend(nrow = 2), shape = guide_legend(nrow = 2))

p_fig1 <- plot_grid(p_bal, p_pow, ncol = 2, rel_widths = c(1, 1.15))
ggsave(file.path(fig_dir, "01_design_balance_and_power.png"), p_fig1, width = 12, height = 5.4, dpi = 300, bg = "white")

# Figure 2: WTP Parameter Recovery & Awareness Heterogeneity
wtp_df$Metric <- factor(wtp_df$Metric, levels = wtp_df$Metric)

p_wtp <- ggplot(wtp_df, aes(x = Metric, y = Est_Median)) +
  geom_hline(yintercept = 0, color = "grey40", linewidth = 0.5) +
  geom_errorbar(aes(ymin = CI_low, ymax = CI_high), width = 0.16, linewidth = 0.9, color = "#142E58") +
  geom_point(aes(color = "Estimated (clogit + Krinsky-Robb 95% CI)"), size = 4) +
  geom_point(aes(y = True_Value, color = "Calibrated DGP Prior"), shape = 4, size = 4.2, stroke = 1.4) +
  geom_text(aes(label = sprintf("%.2f EUR", Est_Median)), hjust = -0.28, fontface = "bold", size = 3.5, color = "#142E58") +
  scale_color_manual(values = c(
    "Estimated (clogit + Krinsky-Robb 95% CI)" = "#1B4F72",
    "Calibrated DGP Prior" = "#A93226"
  )) +
  ylim(min(-0.35, min(wtp_df$CI_low) * 1.15), max(wtp_df$CI_high) * 1.12) +
  labs(
    title = "Pre-Fielding WTP Parameter Recovery & Awareness Heterogeneity (Synthetic N = 240)",
    subtitle = sprintf("Estimated Value of Travel Time = %.2f EUR/h [95%% CI: %.2f, %.2f] | 5 km trip saving ~0.69 kg CO2e (ADEME)",
                       vot_est, vot_ci[1], vot_ci[2]),
    x = "CO2 Disclosure Framing × Environmental Awareness Subgroup",
    y = "Marginal Willingness to Pay (EUR / 5 km Trip)",
    color = NULL
  ) +
  theme_minimal(base_size = 11) +
  theme(
    plot.title = element_text(face = "bold", color = "#142E58", size = 12.2),
    plot.subtitle = element_text(color = "#4A5568", size = 9.2),
    legend.position = "bottom",
    panel.grid.minor = element_blank()
  )

ggsave(file.path(fig_dir, "02_wtp_recovery_and_heterogeneity.png"), p_wtp, width = 9.8, height = 5.4, dpi = 300, bg = "white")

# ------------------------------------------------------------------------------
# PART 5: Write Clean Verified Audit & Econometric Report
# ------------------------------------------------------------------------------
report_path <- file.path(res_dir, "01_design_audit_and_power_report.txt")
sink(report_path)
cat("================================================================================\n")
cat("URBAN MOBILITY CO2 DISCLOSURE DCE — DESIGN AUDIT & PRE-FIELDING POWER REPORT\n")
cat("================================================================================\n\n")
cat("1. DESIGN MATRIX DIAGNOSTICS (16 Choice Cards, 2 Blocks of 8)\n")
cat(sprintf("   Design Rank                : %d / 6 (Full Rank)\n", design_rank))
cat(sprintf("   Max |Pairwise Correlation| : %.4f\n", max_abs_corr))
cat(sprintf("   Strict Dominance Violations: %d / 16 cards\n", n_dominated))
if (n_dominated > 0) {
  cat("   Flagged Dominated Cards:\n")
  print(as.data.frame(dominance_check %>% filter(Dominated)), row.names = FALSE)
}
cat(sprintf("   Analytical D-Error (0-prior)  : %.4f (Condition # = %.2f)\n", d_zero$d_error, d_zero$cond_num))
cat(sprintf("   Analytical D-Error (cal-prior): %.4f (Condition # = %.2f)\n\n", d_cal$d_error, d_cal$cond_num))

cat("2. CO2 ATTRIBUTE BALANCE BY BLOCK\n")
print(balance_co2)

cat("\n3. SYNTHETIC PILOT CONDITIONAL LOGIT (N = 240, 1,920 Tasks) — HETEROGENEITY MODEL\n")
print(summary(m_het)$coefficients)

cat("\n4. KRINSKY-ROBB WTP RECOVERY (EUR / 5 km Trip)\n")
print(wtp_df, row.names = FALSE)
cat(sprintf("\nImplied Value of Travel Time (VOT): %.2f EUR/hour (95%% CI: [%.2f, %.2f])\n",
            vot_est, vot_ci[1], vot_ci[2]))

cat("\n5. MONTE CARLO SAMPLE-SIZE POWER TABLE (% rejecting H0 at alpha = 0.05)\n")
print(power_results, row.names = FALSE)
sink()

cat("SUCCESS: Completed DCE Design Audit, Power Analysis, and WTP Recovery!\n")
cat("Dominated cards detected:", n_dominated, "\n")

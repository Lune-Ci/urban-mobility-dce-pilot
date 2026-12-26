"""
02_llm_silicon_pilot.py
Pre-Fielding Survey-Flow & Schema Dry-Run Harness (LLM Silicon Pilot) for the Urban Mobility CO2 Disclosure DCE.
Generates 2x2 balanced synthetic student personas (environmental awareness x choice block) to stress-test
questionnaire wording, JSON response parsing, and long-format CSV schema compatibility with
src/r/01_design_audit_and_power.R (survival::clogit) prior to human survey deployment.

Note: This harness is strictly for pre-launch prompt and data-schema dry-runs; formal WTP and VOT
estimation must rely exclusively on real human survey respondents.

Zero third-party dependencies (uses Python 3 standard library only).

Usage:
    export LLM_API_KEY="your_key"
    export LLM_BASE_URL="https://api.openai.com/v1"   # or compatible endpoint
    export LLM_MODEL="gpt-4o-mini"
    python3 src/python/02_llm_silicon_pilot.py --n-personas 20 --dry-run
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import random
import urllib.request
from pathlib import Path
from typing import Dict, List

ROOT_DIR = Path(__file__).resolve().parents[2]
CARDS_PATH = ROOT_DIR / "data" / "choice_cards_16.csv"
DEFAULT_OUT = ROOT_DIR / "results" / "llm_silicon_pilot_choices.csv"

ADEME_CALIBRATION_NOTE = (
    "Reference calibration (ADEME Base Empreinte, 5 km urban trip in Montpellier): "
    "tramway emits 21.5 g CO2e (4.3 g/pkm), solo electric car emits 335 g CO2e, "
    "and solo combustion car emits ~710 g CO2e."
)


def load_cards(path: Path) -> Dict[int, List[dict]]:
    grouped: Dict[int, List[dict]] = {}
    with open(path, encoding="utf-8") as f:
        for row in csv.DictReader(f):
            cid = int(row["card_id"])
            grouped.setdefault(cid, []).append(row)
    return grouped


def generate_personas(n: int, seed: int = 2026) -> List[dict]:
    rng = random.Random(seed)
    budgets = ["tight (<450 EUR/mo)", "moderate (450-750 EUR/mo)", "comfortable (>750 EUR/mo)"]
    modes = ["tram/bus pass", "bicycle/walking", "occasional car"]
    personas = []
    for i in range(1, n + 1):
        # 2x2 balanced stratification so high_aware and block are orthogonal (zero collinearity)
        high_aware = 1 if i % 2 == 0 else 0
        block = 1 if ((i - 1) // 2) % 2 == 0 else 2
        personas.append({
            "resp_id": i,
            "block": block,
            "age": rng.randint(19, 25),
            "budget": rng.choice(budgets),
            "usual_mode": rng.choice(modes),
            "high_aware": high_aware,
            "awareness_desc": (
                "High environmental concern; actively checks climate footprints when feasible"
                if high_aware else
                "Moderate/low climate salience; prioritizes speed, reliability, and low fare"
            ),
        })
    return personas


def build_prompt(persona: dict, alt_a: dict, alt_b: dict) -> str:
    def fmt_alt(label: str, row: dict) -> str:
        wait_txt = "10-15 min wait" if int(row["wait_long"]) == 1 else "<= 5 min wait"
        crowd_txt = "Standing/crowded" if int(row["crowded"]) == 1 else "Seated/comfortable"
        return (
            f"Option {label}: CO2={row['co2_info']}, Cost={float(row['cost_eur']):.2f} EUR, "
            f"Travel Time={row['time_min']} min, Access/Wait={wait_txt}, Comfort={crowd_txt}."
        )

    return (
        f"You are simulating a university student in Montpellier, France (age {persona['age']}, "
        f"monthly budget: {persona['budget']}, usual commute: {persona['usual_mode']}). "
        f"Profile: {persona['awareness_desc']}.\n"
        f"{ADEME_CALIBRATION_NOTE}\n"
        "Scenario: Planning a typical 5 km one-way trip between home, campus, and city center.\n"
        f"{fmt_alt('A', alt_a)}\n"
        f"{fmt_alt('B', alt_b)}\n"
        "Option OptOut: I keep my usual travel habit.\n\n"
        'Respond ONLY with strict JSON: {"choice": "A" | "B" | "OptOut", "reason": "<1 short sentence>"}'
    )


def query_llm(prompt: str, api_key: str, base_url: str, model: str) -> dict:
    payload = json.dumps({
        "model": model,
        "temperature": 0.2,
        "response_format": {"type": "json_object"},
        "messages": [
            {"role": "system", "content": "Return strict valid JSON only."},
            {"role": "user", "content": prompt},
        ],
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{base_url.rstrip('/')}/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return json.loads(data["choices"][0]["message"]["content"])


def main() -> None:
    parser = argparse.ArgumentParser(description="LLM Silicon-Sampling Pilot for Urban Mobility DCE")
    parser.add_argument("--n-personas", type=int, default=10, help="Number of synthetic student personas")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUT, help="Output CSV path")
    parser.add_argument("--dry-run", action="store_true", help="Print sample prompt and validate schema without API calls")
    args = parser.parse_args()

    cards = load_cards(CARDS_PATH)
    personas = generate_personas(args.n_personas)

    if args.dry_run:
        sample_p = personas[0]
        sample_card = next(c for c in cards.values() if int(c[0]["block"]) == sample_p["block"])
        print("=== DRY RUN SAMPLE PROMPT ===")
        print(build_prompt(sample_p, sample_card[0], sample_card[1]))
        print(f"\nValidated {len(cards)} choice cards and {len(personas)} personas.")
        return

    api_key = os.environ.get("LLM_API_KEY", "")
    if not api_key:
        raise SystemExit("Set LLM_API_KEY environment variable (or run with --dry-run).")

    base_url = os.environ.get("LLM_BASE_URL", "https://api.openai.com/v1")
    model = os.environ.get("LLM_MODEL", "gpt-4o-mini")

    args.output.parent.mkdir(parents=True, exist_ok=True)
    fieldnames = [
        "resp_id", "block", "card_id", "alt", "high_aware", "co2_num", "co2_label",
        "cost_eur", "time_min", "wait_long", "crowded", "opt_out", "choice", "reason",
    ]
    with open(args.output, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        for p in personas:
            block_cards = [alts for alts in cards.values() if int(alts[0]["block"]) == p["block"]]
            for alts in block_cards:
                alt_a, alt_b = alts[0], alts[1]
                ans = query_llm(build_prompt(p, alt_a, alt_b), api_key, base_url, model)
                chosen = ans.get("choice", "OptOut")
                reason = ans.get("reason", "")
                for row in (alt_a, alt_b):
                    writer.writerow({
                        "resp_id": p["resp_id"], "block": p["block"], "card_id": row["card_id"],
                        "alt": row["alt"], "high_aware": p["high_aware"],
                        "co2_num": row["co2_num"], "co2_label": row["co2_label"],
                        "cost_eur": row["cost_eur"], "time_min": row["time_min"],
                        "wait_long": row["wait_long"], "crowded": row["crowded"],
                        "opt_out": 0, "choice": int(chosen == row["alt"]), "reason": reason,
                    })
                writer.writerow({
                    "resp_id": p["resp_id"], "block": p["block"], "card_id": alt_a["card_id"],
                    "alt": "OptOut", "high_aware": p["high_aware"],
                    "co2_num": 0, "co2_label": 0, "cost_eur": 0, "time_min": 0,
                    "wait_long": 0, "crowded": 0, "opt_out": 1,
                    "choice": int(chosen == "OptOut"), "reason": reason,
                })
    print(f"Saved LLM silicon-pilot choices to {args.output}")


if __name__ == "__main__":
    main()

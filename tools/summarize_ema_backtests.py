#!/usr/bin/env python3
import json
from pathlib import Path

root = Path("backtest-output")
modes = ["none", "trend", "cross", "hybrid"]
reports = {}
for mode in modes:
    path = root / mode / "backtest_report.json"
    if not path.exists():
        raise SystemExit(f"Missing backtest report: {path}")
    reports[mode] = json.loads(path.read_text(encoding="utf-8"))

lines = [
    "# BTC Radar 6.0 — EMA 10/21 comparison",
    "",
    "All variants use the same Binance BTCUSDT daily data, 18-month window,",
    "730-day warm-up, 0.10% fee per side, next-day-open execution and 70/70",
    "entry/exit thresholds. No slippage is modeled.",
    "",
    "| Variant | Net return | Max drawdown | Trades | Win rate | Exposure | Buy signals | Sell signals |",
    "|---|---:|---:|---:|---:|---:|---:|---:|",
]
for mode in modes:
    r = reports[mode]
    st, data = r["strategy"], r["data"]
    lines.append(
        f"| {mode} | {st['net_return_pct']:.2f}% | {st['max_drawdown_pct']:.2f}% "
        f"| {st['trades']} | {st['win_rate_pct']:.2f}% | {st['exposure_pct']:.2f}% "
        f"| {data['buy_conditions']} | {data['sell_conditions']} |"
    )
lines += [
    "",
    "## EMA modes",
    "- none: original scores; no EMA contribution.",
    "- trend: 90% original setup score + 10% EMA 10/21 ordering score.",
    "- cross: 90% original setup score + 10 points only on a fresh EMA crossover; "
    "confirmation is reweighted to 85% original + 15 points on a fresh cross.",
    "- hybrid: 90% original setup score + 10% EMA ordering score; confirmation "
    "is reweighted to 85% original + 15 points on a fresh crossover. This matches "
    "the proposed app implementation.",
    "",
    "A positive result on this single period is not proof of a robust edge. Compare "
    "drawdown, trade count, exposure and out-of-sample periods before selecting a mode.",
    "",
]
(root / "ema_comparison.md").write_text("\n".join(lines), encoding="utf-8")
(root / "ema_comparison.json").write_text(json.dumps({
    mode: {
        "net_return_pct": reports[mode]["strategy"]["net_return_pct"],
        "max_drawdown_pct": reports[mode]["strategy"]["max_drawdown_pct"],
        "trades": reports[mode]["strategy"]["trades"],
        "win_rate_pct": reports[mode]["strategy"]["win_rate_pct"],
        "exposure_pct": reports[mode]["strategy"]["exposure_pct"],
        "buy_conditions": reports[mode]["data"]["buy_conditions"],
        "sell_conditions": reports[mode]["data"]["sell_conditions"],
    } for mode in modes
}, indent=2), encoding="utf-8")
print("\n".join(lines))

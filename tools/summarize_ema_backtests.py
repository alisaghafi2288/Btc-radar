#!/usr/bin/env python3
import json
from pathlib import Path

root = Path("backtest-output")
modes = ["none", "ema_cross", "trail3", "trail35", "trail4", "trail5"]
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
    "730-day warm-up, 0.10% fee per side and next-day-open execution.",
    "The baseline uses 70/70 setup/confirmation thresholds; EMA variants use",
    "fresh 10/21 crossovers, with optional close-based trailing exits. No slippage is modeled.",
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
    "- none: original mean-reversion setup and confirmation strategy.",
    "- ema_cross: buy on fresh EMA10/EMA21 bullish cross; sell on fresh bearish cross.",
    "- trail3 / trail35 / trail4 / trail5: same EMA crossover entries, but exit also occurs "
    "when a completed daily close falls 3% / 3.5% / 4% / 5% below the highest close since entry.",
    "- EMA trend scores are displayed separately from the mean-reversion setup scores; "
    "they are not blended into or allowed to suppress the existing scores.",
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

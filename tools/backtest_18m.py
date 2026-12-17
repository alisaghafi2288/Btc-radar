#!/usr/bin/env python3
"""Reproducible 18-month BTC Radar 6.1 daily spot backtest.

Mirrors lib/main.dart's signalScores() and indicator helpers. Uses only completed
daily candles to form signals, then executes at the following candle's open.
The current in-progress candle may be used only as the final execution/mark bar.
"""
import argparse
import csv
import json
import math
import os
import sys
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

FEE = 0.001  # 0.10% spot fee per side; no VIP discount assumed
BAR_MS = 86_400_000
USER_AGENT = "BTC-Radar-Backtest/1.0"


def subtract_months(d, months):
    month = d.month - 1 - months
    year = d.year + month // 12
    month = month % 12 + 1
    import calendar
    day = min(d.day, calendar.monthrange(year, month)[1])
    return d.replace(year=year, month=month, day=day)


def fetch_klines(start_ms, end_ms):
    errors = []
    for base in ("https://api.binance.com", "https://data-api.binance.vision"):
        rows, cursor = [], start_ms
        try:
            while cursor <= end_ms:
                params = urllib.parse.urlencode({
                    "symbol": "BTCUSDT", "interval": "1d",
                    "startTime": cursor, "endTime": end_ms, "limit": 1000,
                })
                req = urllib.request.Request(
                    base + "/api/v3/klines?" + params,
                    headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
                )
                with urllib.request.urlopen(req, timeout=30) as response:
                    page = json.loads(response.read().decode("utf-8"))
                if not page:
                    break
                rows.extend(page)
                last_open = int(page[-1][0])
                next_cursor = last_open + BAR_MS
                if next_cursor <= cursor or len(page) < 1000:
                    break
                cursor = next_cursor
            if rows:
                # Deduplicate by open time and retain chronological order.
                unique = {int(row[0]): row for row in rows}
                return [unique[k] for k in sorted(unique)]
        except Exception as exc:
            errors.append(f"{base}: {type(exc).__name__}: {exc}")
    raise RuntimeError("Could not retrieve Binance BTCUSDT daily candles. " + " | ".join(errors))


def sma(xs, n):
    w = xs[-min(n, len(xs)):]
    return sum(w) / len(w)


def ema_series(xs, n):
    k = 2.0 / (n + 1.0)
    out = [xs[0]]
    for value in xs[1:]:
        out.append(value * k + out[-1] * (1.0 - k))
    return out


def ema_cross_state(prices):
    e10 = ema_series(prices, 10)
    e21 = ema_series(prices, 21)
    bullish = e10[-1] > e21[-1]
    bearish = e21[-1] > e10[-1]
    crossed_up = len(prices) > 1 and e10[-2] <= e21[-2] and e10[-1] > e21[-1]
    crossed_down = len(prices) > 1 and e10[-2] >= e21[-2] and e10[-1] < e21[-1]
    spread_pct = (e10[-1] / e21[-1] - 1.0) * 100.0 if e21[-1] else 0.0
    return e10[-1], e21[-1], bullish, bearish, crossed_up, crossed_down, spread_pct


def rsi_series(prices, period):
    out = [None] * len(prices)
    if period <= 0 or len(prices) <= period:
        return out
    avg_gain = avg_loss = 0.0
    for i in range(1, period + 1):
        change = prices[i] - prices[i - 1]
        if change > 0:
            avg_gain += change
        else:
            avg_loss -= change
    avg_gain /= period
    avg_loss /= period

    def current():
        if avg_gain == 0 and avg_loss == 0:
            return 50.0
        if avg_loss == 0:
            return 100.0
        if avg_gain == 0:
            return 0.0
        return 100.0 - 100.0 / (1.0 + avg_gain / avg_loss)

    out[period] = current()
    for i in range(period + 1, len(prices)):
        change = prices[i] - prices[i - 1]
        gain = change if change > 0 else 0.0
        loss = -change if change < 0 else 0.0
        avg_gain = (avg_gain * (period - 1) + gain) / period
        avg_loss = (avg_loss * (period - 1) + loss) / period
        out[i] = current()
    return out


def macd_hist(prices):
    if len(prices) < 35:
        return 0.0
    e12, e26 = ema_series(prices, 12), ema_series(prices, 26)
    line = [a - b for a, b in zip(e12, e26)]
    signal = ema_series(line, 9)
    return line[-1] - signal[-1]


def volume_trend(volumes):
    if len(volumes) < 30:
        return 1.0
    base = sma(volumes, 30)
    return 1.0 if base == 0 else sma(volumes, 7) / base


def bollinger_position(prices, n=20):
    if len(prices) < n:
        return 0.5
    window = prices[-n:]
    mean = sum(window) / n
    variance = sum((v - mean) ** 2 for v in window) / n
    sd = math.sqrt(variance)
    if sd == 0:
        return 0.5
    lower, upper = mean - 2 * sd, mean + 2 * sd
    return max(0.0, min(1.0, (prices[-1] - lower) / (upper - lower)))


def stochastic_rsi(prices):
    period = 14
    if len(prices) < 32:
        return [], []
    rsis = rsi_series(prices, period)
    raw = []
    for i in range(period * 2 - 1, len(prices)):
        window = [v for v in rsis[i - period + 1:i + 1] if v is not None]
        if len(window) != period:
            continue
        low, high = min(window), max(window)
        raw.append(50.0 if high == low else (rsis[i] - low) / (high - low) * 100.0)
    k = [sum(raw[i - 2:i + 1]) / 3.0 for i in range(2, len(raw))]
    d = [sum(k[i - 2:i + 1]) / 3.0 for i in range(2, len(k))]
    return k[-len(d):] if d else [], d


def bounded(value, maximum):
    return max(0.0, min(maximum, value))


def signal_scores(prices, volumes, ema_mode='none'):
    if len(prices) < 200 or len(volumes) < 30:
        return None
    p = prices[-1]
    s20, s50, s200 = sma(prices, 20), sma(prices, 50), sma(prices, 200)
    rsis = rsi_series(prices, 14)
    rr = rsis[-1] if rsis[-1] is not None else 50.0
    year = prices[-365:] if len(prices) > 365 else prices
    high = max(year)
    dd = 0.0 if high == 0 else p / high - 1.0
    macd_now = macd_hist(prices)
    macd_prev = macd_hist(prices[:-1])
    improving, weakening = macd_now > macd_prev, macd_now < macd_prev
    vol = volume_trend(volumes)
    bb = bollinger_position(prices, 20)
    rsi_last = rsis[-1] if rsis[-1] is not None else 50.0
    rsi_prev = rsis[-2] if rsis[-2] is not None else 50.0
    rsi_up = len(rsis) > 1 and rsi_last > rsi_prev
    rsi_down = len(rsis) > 1 and rsi_last < rsi_prev
    k_values, d_values = stochastic_rsi(prices)
    has_stoch = len(k_values) >= 2 and bool(d_values)
    k = k_values[-1] if has_stoch else 50.0
    d = d_values[-1] if has_stoch else 50.0
    k_up = has_stoch and k_values[-1] > k_values[-2]
    ema10, ema21, ema_bull, ema_bear, ema_cross_up, ema_cross_down, ema_spread_pct = ema_cross_state(prices)
    ema_buy_factor = bounded(max(0.0, ema_spread_pct) / 0.75 * 10.0, 10.0)
    ema_sell_factor = bounded(max(0.0, -ema_spread_pct) / 0.75 * 10.0, 10.0)

    buy = [
        bounded((42 - rr) * 1.25, 25),
        bounded((-dd - 0.15) * 45, 20),
        bounded((0.40 - bb) * 50, 15),
        bounded((1 - p / s50) * 18 + (1 - p / s200) * 17, 15),
        bounded((macd_now - macd_prev) / (p * 0.01) * 8, 15) if improving else 0,
        bounded((vol - 1) * 10, 10) if improving and vol > 1 else 0,
    ]
    sell = [
        bounded((rr - 58) * 1.2, 25),
        bounded((dd + 0.30) * 75, 20),
        bounded((bb - 0.60) * 50, 15),
        bounded((p / s50 - 1) * 18 + (p / s200 - 1) * 17, 15),
        bounded((macd_prev - macd_now) / (p * 0.01) * 8, 15) if weakening else 0,
        bounded((vol - 1) * 10, 10) if weakening and vol > 1 else 0,
    ]

    # EMA modes are deliberately tested separately:
    # trend = persistent 10/21 ordering contributes a 10-point weighted factor;
    # cross = only a fresh crossover contributes that factor;
    # hybrid = trend state contributes to setup and a fresh cross to confirmation.
    if ema_mode not in ('none', 'trend', 'cross', 'hybrid', 'ema_cross', 'trail3', 'trail35', 'trail4', 'trail5'):
        raise ValueError(f'Unknown EMA mode: {ema_mode}')
    if ema_mode == 'trend':
        buy = [v * 0.9 for v in buy] + [ema_buy_factor]
        sell = [v * 0.9 for v in sell] + [ema_sell_factor]
    elif ema_mode == 'cross':
        buy = [v * 0.9 for v in buy] + [10.0 if ema_cross_up else 0.0]
        sell = [v * 0.9 for v in sell] + [10.0 if ema_cross_down else 0.0]
    elif ema_mode == 'hybrid':
        buy = [v * 0.9 for v in buy] + [ema_buy_factor]
        sell = [v * 0.9 for v in sell] + [ema_sell_factor]

    buy_confirm = sell_confirm = 0.0
    if improving:
        buy_confirm += 30
    if weakening:
        sell_confirm += 30
    if rsi_up:
        buy_confirm += 25
    if rsi_down:
        sell_confirm += 25
    if p > s20:
        buy_confirm += 20
    if p < s20:
        sell_confirm += 20
    if has_stoch and k > d and k_up:
        buy_confirm += 15
    elif has_stoch and k < d and not k_up:
        sell_confirm += 15
    if vol > 1:
        if improving:
            buy_confirm += 10
        if weakening:
            sell_confirm += 10
    if ema_mode in ('cross', 'hybrid'):
        buy_confirm = buy_confirm * 0.85 + (15.0 if ema_cross_up else 0.0)
        sell_confirm = sell_confirm * 0.85 + (15.0 if ema_cross_down else 0.0)
    return {
        "buy": min(100.0, sum(buy)), "sell": min(100.0, sum(sell)),
        "buy_confirmation": min(100.0, buy_confirm),
        "sell_confirmation": min(100.0, sell_confirm),
        "ema10": ema10, "ema21": ema21,
        "ema_bull": ema_bull, "ema_bear": ema_bear,
        "ema_cross_up": ema_cross_up, "ema_cross_down": ema_cross_down,
        "ema_spread_pct": ema_spread_pct,
    }


def max_drawdown(values):
    peak, worst = values[0], 0.0
    for value in values:
        peak = max(peak, value)
        if peak > 0:
            worst = min(worst, value / peak - 1.0)
    return worst


def pct(x):
    return round(x * 100.0, 2)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-dir", default="backtest-output")
    parser.add_argument("--fee", type=float, default=FEE,
                        help="fee per side as decimal; default 0.001 = 0.10%%")
    parser.add_argument("--ema-mode", choices=["none", "trend", "cross", "hybrid", "ema_cross", "trail3", "trail35", "trail4", "trail5"],
                        default="none", help="EMA 10/21 strategy experiment")
    parser.add_argument("--start-date", help="Optional UTC test start date YYYY-MM-DD")
    parser.add_argument("--end-date", help="Optional UTC test end date YYYY-MM-DD")
    args = parser.parse_args()
    if args.fee < 0 or args.fee >= 0.05:
        raise SystemExit("Fee must be between 0 and 5 percent per side.")

    now = datetime.now(timezone.utc)
    start_date = datetime.strptime(args.start_date, "%Y-%m-%d").date() if args.start_date else subtract_months(now.date(), 18)
    end_date = datetime.strptime(args.end_date, "%Y-%m-%d").date() if args.end_date else now.date()
    if end_date < start_date:
        raise SystemExit("--end-date must be on or after --start-date")
    warmup_date = start_date - timedelta(days=730)
    start_ms = int(datetime(warmup_date.year, warmup_date.month, warmup_date.day,
                             tzinfo=timezone.utc).timestamp() * 1000)
    if args.end_date:
        # Exclusive next-midnight cutoff for completion checks; Binance endTime is inclusive.
        end_ms = int(datetime(end_date.year, end_date.month, end_date.day,
                              tzinfo=timezone.utc).timestamp() * 1000) + BAR_MS
        query_end_ms = end_ms - 1
    else:
        end_ms = int(now.timestamp() * 1000)
        query_end_ms = end_ms
    raw = fetch_klines(start_ms, query_end_ms)
    candles = []
    for row in raw:
        opened, closed = int(row[0]), int(row[6])
        candles.append({
            "open_time": opened, "close_time": closed,
            "date": datetime.fromtimestamp(opened / 1000, timezone.utc).date().isoformat(),
            "open": float(row[1]), "high": float(row[2]), "low": float(row[3]),
            "close": float(row[4]), "volume": float(row[5]),
            "complete": closed < end_ms,
        })
    completed_idx = [i for i, c in enumerate(candles) if c["complete"]]
    if not completed_idx:
        raise RuntimeError("No completed daily candles were returned.")
    last_complete = completed_idx[-1]
    start_idx = next((i for i, c in enumerate(candles)
                      if c["date"] >= start_date.isoformat()), None)
    if start_idx is None or start_idx < 1:
        raise RuntimeError("Historical data does not cover the requested 18-month period.")
    if candles[start_idx]["date"] != start_date.isoformat():
        raise RuntimeError(f"Missing first requested candle: expected {start_date}, got {candles[start_idx]['date']}")
    if start_idx < 730:
        raise RuntimeError("Insufficient 730-day warm-up history for app-equivalent MACD calculation.")

    # Daily close signals are calculated only on completed candles. They are
    # acted on at the next daily candle's open, including today's live open.
    fee = args.fee
    cash, qty = 1.0, 0.0
    in_position = False
    entry = None
    position_peak = 0.0
    trailing_pct = {'trail3': 0.03, 'trail35': 0.035, 'trail4': 0.04, 'trail5': 0.05}.get(args.ema_mode, 0.0)
    trades, equity_curve, signal_rows = [], [], []
    buy_conditions = sell_conditions = 0
    exposure_days = 0
    first_exec_date = None

    for j in range(start_idx + 1, len(candles)):
        i = j - 1
        if i > last_complete:
            break
        if candles[i]["date"] < start_date.isoformat():
            continue
        # The app keeps the latest 730 daily candles in its Market model.
        lo = max(0, i - 729)
        hist = candles[lo:i + 1]
        prices = [c["close"] for c in hist]
        volumes = [c["volume"] for c in hist]
        score = signal_scores(prices, volumes, args.ema_mode)
        if score is None:
            continue
        trailing_exit = False
        if args.ema_mode in ('ema_cross', 'trail3', 'trail35', 'trail4', 'trail5'):
            buy_signal = score["ema_cross_up"]
            if in_position and trailing_pct > 0:
                position_peak = max(position_peak, prices[-1])
                trailing_exit = prices[-1] <= position_peak * (1.0 - trailing_pct)
            sell_signal = score["ema_cross_down"] or trailing_exit
        else:
            buy_signal = score["buy"] >= 70 and score["buy_confirmation"] >= 70
            sell_signal = score["sell"] >= 70 and score["sell_confirmation"] >= 70
        buy_conditions += int(buy_signal)
        sell_conditions += int(sell_signal)
        exec_bar = candles[j]
        exec_price = exec_bar["open"]
        action = "HOLD"

        if not in_position and buy_signal:
            before = cash
            qty = cash * (1.0 - fee) / exec_price
            cash = 0.0
            in_position = True
            position_peak = exec_price
            entry = {
                "date": exec_bar["date"], "price": exec_price,
                "capital_before": before, "fee_rate": fee,
            }
            action = "BUY"
            first_exec_date = first_exec_date or exec_bar["date"]
        elif in_position and sell_signal:
            proceeds = qty * exec_price * (1.0 - fee)
            pnl = proceeds - entry["capital_before"]
            trades.append({
                "entry_date": entry["date"], "entry_price": entry["price"],
                "exit_date": exec_bar["date"], "exit_price": exec_price,
                "holding_days": (datetime.fromisoformat(exec_bar["date"]) -
                                 datetime.fromisoformat(entry["date"])).days,
                "net_return_pct": pct(proceeds / entry["capital_before"] - 1.0),
                "net_pnl_on_initial_1x": round(pnl, 8),
                "exit_reason": ("ema_trailing_stop" if trailing_exit else
                                "ema_cross_down" if args.ema_mode in ('ema_cross', 'trail3', 'trail4', 'trail5')
                                else "confirmed_sell"),
            })
            cash, qty, in_position, entry = proceeds, 0.0, False, None
            position_peak = 0.0
            action = "SELL"

        mark = exec_bar["close"]
        equity = qty * mark * (1.0 - fee) if in_position else cash
        exposure_days += int(in_position)
        signal_rows.append({
            "signal_date": candles[i]["date"],
            "buy_score": round(score["buy"], 4),
            "sell_score": round(score["sell"], 4),
            "buy_confirmation": round(score["buy_confirmation"], 4),
            "sell_confirmation": round(score["sell_confirmation"], 4),
            "ema10": round(score["ema10"], 4),
            "ema21": round(score["ema21"], 4),
            "ema_state": "BULLISH" if score["ema_bull"] else ("BEARISH" if score["ema_bear"] else "NEUTRAL"),
            "ema_cross": "BUY" if score["ema_cross_up"] else ("SELL" if score["ema_cross_down"] else ""),
            "ema_spread_pct": round(score["ema_spread_pct"], 5),
            "ema_trailing_stop": round(position_peak * (1.0 - trailing_pct), 4) if in_position and trailing_pct > 0 else 0.0,
            "ema_trailing_exit": trailing_exit,
            "executed_action_at_next_open": action,
            "execution_date": exec_bar["date"],
            "execution_open": exec_price,
            "mark_close": mark,
            "equity": equity,
            "in_position": in_position,
        })
        equity_curve.append({"date": exec_bar["date"], "equity": equity})

    final_bar = candles[-1]
    final_price = final_bar["close"]
    if in_position:
        proceeds = qty * final_price * (1.0 - fee)
        pnl = proceeds - entry["capital_before"]
        trades.append({
            "entry_date": entry["date"], "entry_price": entry["price"],
            "exit_date": final_bar["date"], "exit_price": final_price,
            "holding_days": (datetime.fromisoformat(final_bar["date"]) -
                             datetime.fromisoformat(entry["date"])).days,
            "net_return_pct": pct(proceeds / entry["capital_before"] - 1.0),
            "net_pnl_on_initial_1x": round(pnl, 8),
            "exit_reason": "end_of_test_liquidation",
        })
        cash, qty, in_position = proceeds, 0.0, False
        if equity_curve:
            equity_curve[-1]["equity"] = cash

    strategy_final = cash
    benchmark_entry = candles[start_idx + 1]["open"]
    benchmark_final = ((1.0 - fee) / benchmark_entry) * final_price * (1.0 - fee)
    benchmark_curve = [
        {"date": row["date"],
         "equity": ((1.0 - fee) / benchmark_entry) *
                   next(c["close"] for c in candles if c["date"] == row["date"]) * (1.0 - fee)}
        for row in equity_curve
    ]
    strategy_values = [1.0] + [r["equity"] for r in equity_curve]
    benchmark_values = [1.0] + [r["equity"] for r in benchmark_curve]
    days = max(1, (datetime.fromisoformat(final_bar["date"]) -
                   datetime.fromisoformat(candles[start_idx + 1]["date"])).days)
    strategy_cagr = strategy_final ** (365.25 / days) - 1.0 if strategy_final > 0 else -1.0
    benchmark_cagr = benchmark_final ** (365.25 / days) - 1.0 if benchmark_final > 0 else -1.0
    wins = [t for t in trades if t["net_pnl_on_initial_1x"] > 0]
    losses = [t for t in trades if t["net_pnl_on_initial_1x"] < 0]
    gross_wins = sum(t["net_pnl_on_initial_1x"] for t in wins)
    gross_losses = abs(sum(t["net_pnl_on_initial_1x"] for t in losses))
    profit_factor = gross_wins / gross_losses if gross_losses else (None if not gross_wins else "infinite")

    if args.ema_mode in ('ema_cross', 'trail3', 'trail35', 'trail4', 'trail5'):
        entry_rule = "Fresh EMA10 cross above EMA21; execute at next daily open."
        exit_rule = ("Fresh EMA21 cross above EMA10 OR close-based trailing exit; execute at next daily open."
                     if trailing_pct > 0 else
                     "Fresh EMA21 cross above EMA10; execute at next daily open.")
    else:
        entry_rule = "BUY score >= 70 AND BUY confirmation >= 70; next daily open."
        exit_rule = "SELL score >= 70 AND SELL confirmation >= 70; next daily open."

    report = {
        "strategy": f"BTC Radar 6.1 confirmed daily spot strategy (EMA mode: {args.ema_mode})",
        "ema_mode": args.ema_mode,
        "symbol": "BTCUSDT",
        "signal_timeframe": "1d",
        "requested_period_start": start_date.isoformat(),
        "first_execution_date": candles[start_idx + 1]["date"],
        "last_mark_date": final_bar["date"],
        "requested_period_end": end_date.isoformat(),
        "data_as_of_utc": now.isoformat(),
        "signal_rules": {
            "entry": entry_rule,
            "exit": exit_rule,
            "ema_mode": args.ema_mode,
            "ema_rule": "EMA10 above EMA21 is bullish; EMA21 above EMA10 is bearish. Fresh crossovers are separately recorded.",
            "trailing_exit_pct": pct(trailing_pct),
            "execution": "next daily candle open after completed signal candle",
            "shorting": False,
            "position_size": "100% of available equity per entry",
            "fee_per_side_pct": pct(fee),
            "slippage": "not included",
            "stop_loss": (f"close-based trailing {pct(trailing_pct):.2f}% below peak since entry"
                          if trailing_pct > 0 else "none"),
            "warmup": "730 prior daily candles; rolling 730-candle input mirrors app history window",
            "incomplete_candle": "never used to generate a signal; may be used for final next-open execution and mark",
        },
        "data": {
            "source": "Binance Spot BTCUSDT public daily klines",
            "candles_downloaded": len(candles),
            "completed_candles": len(completed_idx),
            "warmup_candles_before_test": start_idx,
            "signal_days_evaluated": len(signal_rows),
            "buy_conditions": buy_conditions,
            "sell_conditions": sell_conditions,
        },
        "strategy": {
            "net_return_pct": pct(strategy_final - 1.0),
            "final_equity_from_1": round(strategy_final, 8),
            "cagr_pct": pct(strategy_cagr),
            "max_drawdown_pct": pct(max_drawdown(strategy_values)),
            "trades": len(trades),
            "win_rate_pct": pct(len(wins) / len(trades)) if trades else 0.0,
            "profit_factor": profit_factor,
            "average_trade_return_pct": round(sum(t["net_return_pct"] for t in trades) / len(trades), 2) if trades else 0.0,
            "average_holding_days": round(sum(t["holding_days"] for t in trades) / len(trades), 1) if trades else 0.0,
            "exposure_pct": pct(exposure_days / max(1, len(equity_curve))),
        },
        "buy_and_hold": {
            "net_return_pct": pct(benchmark_final - 1.0),
            "final_equity_from_1": round(benchmark_final, 8),
            "cagr_pct": pct(benchmark_cagr),
            "max_drawdown_pct": pct(max_drawdown(benchmark_values)),
        },
        "trades_detail": trades,
    }

    out = Path(args.output_dir)
    out.mkdir(parents=True, exist_ok=True)
    (out / "backtest_report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    with (out / "trades.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(trades[0].keys()) if trades else [
            "entry_date", "entry_price", "exit_date", "exit_price", "holding_days",
            "net_return_pct", "net_pnl_on_initial_1x", "exit_reason"])
        writer.writeheader()
        writer.writerows(trades)
    with (out / "daily_equity.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(equity_curve[0].keys()) if equity_curve else ["date", "equity"])
        writer.writeheader()
        writer.writerows(equity_curve)
    with (out / "signals.csv").open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(signal_rows[0].keys()) if signal_rows else [
            "signal_date", "buy_score", "sell_score", "buy_confirmation",
            "sell_confirmation", "executed_action_at_next_open", "execution_date",
            "execution_open", "mark_close", "equity", "in_position"])
        writer.writeheader()
        writer.writerows(signal_rows)

    md = [
        "# BTC Radar 6.1 — 18-month backtest",
        "",
        f"- Period: {report['requested_period_start']} to {report['last_mark_date']} (UTC)",
        f"- Data as of: {now.isoformat()}",
        "- Market: Binance Spot BTCUSDT, daily candles",
        f"- Entry: {entry_rule}",
        f"- Exit: {exit_rule}",
        f"- EMA 10/21 mode: {args.ema_mode} (10 above 21 = bullish; 21 above 10 = bearish)",
        f"- Close-based trailing exit: {pct(trailing_pct):.2f}% below highest close since entry (if enabled)",
        f"- Fees: {pct(fee):.2f}% per side; slippage not included",
        "- No shorting; full-equity position sizing; optional close-based trailing exit as specified above",
        "- Incomplete daily candle is excluded from signal calculation",
        "",
        "| Metric | BTC Radar 6.1 | Buy & Hold |",
        "|---|---:|---:|",
        f"| Net return | {report['strategy']['net_return_pct']:.2f}% | {report['buy_and_hold']['net_return_pct']:.2f}% |",
        f"| CAGR | {report['strategy']['cagr_pct']:.2f}% | {report['buy_and_hold']['cagr_pct']:.2f}% |",
        f"| Maximum drawdown | {report['strategy']['max_drawdown_pct']:.2f}% | {report['buy_and_hold']['max_drawdown_pct']:.2f}% |",
        f"| Trades | {report['strategy']['trades']} | — |",
        f"| Win rate | {report['strategy']['win_rate_pct']:.2f}% | — |",
        f"| Profit factor | {report['strategy']['profit_factor']} | — |",
        f"| Market exposure | {report['strategy']['exposure_pct']:.2f}% | 100% |",
        "",
        "## Data and execution checks",
        f"- Candles downloaded: {len(candles)}; warm-up candles before test: {start_idx}.",
        f"- Evaluated signal days: {len(signal_rows)}; qualifying buy conditions: {buy_conditions}; qualifying sell conditions: {sell_conditions}.",
        "- Signal values are calculated only from information available at each completed daily close.",
        "- Historical signals execute at the following daily open to avoid same-close look-ahead.",
        "- Results are historical simulation, not a forecast. Fees are modeled; spread, slippage, latency and taxes are not.",
        "",
        "## Trades",
        "| Entry | Entry price | Exit | Exit price | Days | Net return | Reason |",
        "|---|---:|---|---:|---:|---:|---|",
    ]
    for t in trades:
        md.append(f"| {t['entry_date']} | {t['entry_price']:.2f} | {t['exit_date']} | {t['exit_price']:.2f} | {t['holding_days']} | {t['net_return_pct']:.2f}% | {t['exit_reason']} |")
    (out / "backtest_report.md").write_text("\n".join(md) + "\n", encoding="utf-8")

    print("\n".join(md))
    print("\nArtifacts written to", out.resolve())


if __name__ == "__main__":
    main()

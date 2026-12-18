# BTC Radar 6.1 by Ali Saghafi

Standalone Flutter Bitcoin radar app using public Binance market data (no API key required).

## Independent signal engine
- Separate BUY SETUP and SELL / TOP-RISK SETUP scores (0–100); neither is calculated as the inverse of the other.
- Separate directional confirmation scores (0–100) using MACD change, Wilder RSI direction, price vs SMA20, Stoch RSI and volume.
- Each setup score exposes its own factor breakdown so a user can see exactly what contributed.
- A strong setup without confirmation is explicitly labelled as a watch, not an entry signal.
- Scores are heuristic indices, not statistically calibrated probabilities.

## Indicators and live market data
- 50-day and 200-day SMA, Wilder RSI (14), MACD, volume trend and Bollinger Band position.
- Stochastic RSI (14, 14, 3, 3) and CCI (20).
- Daily price chart retains 59 completed candles plus the current forming candle.
- The current live daily candle is included in signal scoring and relevant indicators; it is refreshed in place rather than duplicated.
- Live market refresh runs every 30 seconds.
- Daily divergence checks include the current candle as a provisional pivot candidate; signals may change before candle close.
- Daily Elliott reading is shown as an external source count, not as an independently generated count.

## EMA 10/21 trend strategy
- EMA 10 above EMA 21 produces a separate bullish trend score; EMA 21 above EMA 10 produces a separate bearish trend score.
- Fresh bullish / bearish EMA crossovers are displayed as independent trend signals.
- A close-based 3.5% trailing exit is calculated from the highest close since the latest bullish crossover. The current forming candle can trigger it provisionally before close.
- EMA trend scores remain separate from the mean-reversion BUY / SELL setup scores, so the two strategies do not suppress each other.
- The 3.5% trailing exit is a tested heuristic, not a guarantee; it should be checked across more market regimes before being relied on.

## Signal interpretation
- BUY score measures potential bottom / rebound setup strength.
- SELL score measures potential top / downside-risk setup strength.
- Confirmation measures directional follow-through separately.
- BUY and SELL scores can both be low or elevated; they are not opposites.
- A score is not a probability and is not an entry instruction by itself.

## Build APK
GitHub Actions -> Build BTC Radar APK. The workflow runs unit tests and static analysis before building the release APK.

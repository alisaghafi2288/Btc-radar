# BTC Radar 5.8 by Ali Saghafi

Standalone Flutter Bitcoin radar app using public Binance market data (no API key required).

## Indicators and features
- Composite Bitcoin radar score (0-100)
- 50-day and 200-day SMA trend
- RSI (14), MACD, volume trend, Bollinger Band position and drawdown
- Stochastic RSI (14, 14, 3, 3), with thinner K and D lines
- CCI (20) chart using daily typical price (high + low + close) / 3, with +100 / 0 / -100 reference levels
- Daily (1D) is the default timeframe for the charts and indicators; the Stochastic RSI timeframe can still be changed manually.

## Build APK
GitHub Actions -> Build BTC Radar APK -> Run workflow. Download the generated APK from the workflow artifact.

This is a decision-support tool, not a guaranteed prediction system or financial advice.


## Version 5.10 — Daily Elliott source panel

Adds a separate daily Elliott view using the same 60-day BTC daily candlestick chart and retrieves the current daily wave label and source-check timestamp from ElliottCount's Bitcoin page at runtime. The source count is displayed as an external analyst reading, not as an independently generated BTC Radar count. If the source page cannot be reached or its format changes, the panel reports that the latest reading is unavailable rather than inventing a wave label.

Source: https://elliottcount.com/elliott-wave/bitcoin/

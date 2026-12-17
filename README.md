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


## Version 5.9 — Current daily Elliott position
- The Elliott panel is centered on the latest available DAILY candle, with a visible NOW endpoint even when no complete parent count passes the structural filters.
- Reports the current parent-wave candidate and a smaller-degree daily subdivision candidate separately.
- Smaller-degree swings use daily OHLC pivots only; labels remain provisional until the internal structure validates.
- 4H/1H remain supporting context and do not replace the final Daily count.
- An unconfirmed position is shown explicitly rather than forcing a numbered wave.


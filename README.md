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


## Version 5.8 — Daily Elliott full-cycle display\n- Elliott labels are displayed on the Daily (1D) chart only.\n- The engine scans the available daily history for a validated five-wave impulse and then tracks the following correction.\n- 4H and 1H data are supporting validation inputs only; they do not replace the final Daily count.\n- Correction labels remain provisional until enough daily pivots exist; structural scores are not probabilities.\n\n## Version 5.6 — Elliott Wave
- Added a separate BTC/USD daily candlestick chart for an automated Elliott Wave structural candidate.
- Uses confirmed ZigZag pivots (4% reversal, minimum 5 bars), basic impulse-rule checks, and an invalidation level when a candidate passes.
- Existing radar indicators and divergence tools remain available. This is an automated candidate, not a discretionary analyst feed.

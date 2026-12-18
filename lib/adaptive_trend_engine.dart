/// Experimental six-model BTC strategy research engine.
///
/// Signals use completed daily candles only. Entries/exits execute at the next
/// candle open. Fees and slippage are charged on both sides. This is a research
/// comparison, not a live execution or guaranteed signal system.
enum StrategyModel { buyHold, emaTrend, twelveWeekMomentum, breakout55Exit20, trendAtrRisk, adaptiveTrend }

class DailyBar {
  final DateTime time;
  final double open, high, low, close, volume;
  const DailyBar({required this.time, required this.open, required this.high,
    required this.low, required this.close, this.volume = 0});
}

class StrategyStats {
  final StrategyModel model;
  final int trades, wins;
  final double totalReturn, maxDrawdown, profitFactor, exposure;
  const StrategyStats({required this.model, required this.trades,
    required this.wins, required this.totalReturn, required this.maxDrawdown,
    required this.profitFactor, required this.exposure});
  double get winRate => trades == 0 ? 0 : wins / trades * 100;
}

double _ema(List<double> values, int end, int length) {
  if (end + 1 < length) return double.nan;
  final alpha = 2 / (length + 1);
  var value = values[0];
  for (var i = 1; i <= end; i++) {
    value = values[i] * alpha + value * (1 - alpha);
  }
  return value;
}

double _atr(List<DailyBar> bars, int end, int length) {
  if (end < length) return double.nan;
  var total = 0.0;
  for (var i = end - length + 1; i <= end; i++) {
    final previous = bars[i - 1].close;
    final tr = [bars[i].high - bars[i].low,
      (bars[i].high - previous).abs(), (bars[i].low - previous).abs()]
      .reduce((a, b) => a > b ? a : b);
    total += tr;
  }
  return total / length;
}

double _stochRsiK(List<double> close, int end) {
  // RSI(14), stochastic window 14, SMA(3) K. Data ends at [end].
  if (end < 32) return double.nan;
  final rsis = <double>[];
  for (var i = 14; i <= end; i++) {
    var gains = 0.0, losses = 0.0;
    for (var j = i - 13; j <= i; j++) {
      final delta = close[j] - close[j - 1];
      if (delta > 0) { gains += delta; } else { losses -= delta; }
    }
    rsis.add(losses == 0 ? 100 : 100 - 100 / (1 + gains / losses));
  }
  final raw = <double>[];
  for (var i = 13; i < rsis.length; i++) {
    final window = rsis.sublist(i - 13, i + 1);
    final low = window.reduce((a, b) => a < b ? a : b);
    final high = window.reduce((a, b) => a > b ? a : b);
    raw.add(high == low ? 50 : (rsis[i] - low) / (high - low) * 100);
  }
  if (raw.length < 3) return double.nan;
  return (raw[raw.length - 1] + raw[raw.length - 2] + raw[raw.length - 3]) / 3;
}

bool _crossUp(double previous, double current, double level) =>
    previous.isFinite && current.isFinite && previous <= level && current > level;

bool _entry(StrategyModel model, List<double> close, List<DailyBar> bars, int i) {
  final price = close[i];
  final ema50 = _ema(close, i, 50), ema200 = _ema(close, i, 200);
  final momentum = i >= 84 ? price / close[i - 84] - 1 : double.nan;
  final trend = price > ema200 && ema50 > ema200;
  final breakout = i >= 55 &&
      price > close.sublist(i - 55, i).reduce((a, b) => a > b ? a : b);
  final k = _stochRsiK(close, i);
  final previousK = i > 0 ? _stochRsiK(close, i - 1) : double.nan;
  switch (model) {
    case StrategyModel.buyHold:
      return i == 0;
    case StrategyModel.emaTrend:
      return trend && close[i - 1] <= _ema(close, i - 1, 50);
    case StrategyModel.twelveWeekMomentum:
      return momentum > 0 &&
          (i < 85 || close[i - 1] / close[i - 85] - 1 <= 0);
    case StrategyModel.breakout55Exit20:
      return breakout;
    case StrategyModel.trendAtrRisk:
      return trend && momentum > 0 && _crossUp(previousK, k, 20);
    case StrategyModel.adaptiveTrend:
      return trend && momentum > 0 &&
          (breakout || _crossUp(previousK, k, 20));
  }
}

bool _exit(StrategyModel model, List<double> close, int i, double stop) {
  final price = close[i];
  switch (model) {
    case StrategyModel.buyHold:
      return false;
    case StrategyModel.emaTrend:
      return price < _ema(close, i, 50);
    case StrategyModel.twelveWeekMomentum:
      return i >= 84 && price < close[i - 84];
    case StrategyModel.breakout55Exit20:
      return i >= 20 &&
          price < close.sublist(i - 20, i).reduce((a, b) => a < b ? a : b);
    case StrategyModel.trendAtrRisk:
    case StrategyModel.adaptiveTrend:
      return price <= stop || (i >= 20 &&
          price < close.sublist(i - 20, i).reduce((a, b) => a < b ? a : b));
  }
}

/// Compare six long-only models. Requires >=250 bars for indicator warm-up.
/// Default costs: 10 bps fee + 5 bps slippage per side.
List<StrategyStats> compareStrategies(List<DailyBar> bars,
    {double feeBps = 10, double slippageBps = 5}) {
  if (bars.length < 250) return const [];
  final close = bars.map((bar) => bar.close).toList(growable: false);
  final cost = (feeBps + slippageBps) / 10000;
  final results = <StrategyStats>[];
  for (final model in StrategyModel.values) {
    var cash = 1.0, peak = 1.0, maxDrawdown = 0.0;
    var inPosition = false, entry = 0.0, highestClose = 0.0, stop = 0.0;
    var trades = 0, wins = 0, exposureBars = 0;
    final returns = <double>[];
    for (var i = 1; i < bars.length; i++) {
      final signalIndex = i - 1;
      final atr = _atr(bars, signalIndex, 14);
      if (inPosition) {
        exposureBars++;
        highestClose = highestClose > close[signalIndex]
            ? highestClose : close[signalIndex];
        if ((model == StrategyModel.trendAtrRisk ||
            model == StrategyModel.adaptiveTrend) && atr.isFinite) {
          final trailingStop = highestClose - 2 * atr;
          if (trailingStop > stop) stop = trailingStop;
        }
        // If a stop is touched intrabar, assume a conservative stop fill.
        final usesStop = model == StrategyModel.trendAtrRisk ||
            model == StrategyModel.adaptiveTrend;
        final stopHit = usesStop && bars[i].low <= stop;
        final shouldExit = stopHit || _exit(model, close, signalIndex, stop);
        if (shouldExit) {
          final fill = stopHit
              ? (bars[i].open < stop ? bars[i].open : stop)
              : bars[i].open;
          final net = (fill * (1 - cost)) / (entry * (1 + cost));
          cash *= net;
          returns.add(net - 1);
          if (net > 1) wins++;
          trades++;
          inPosition = false;
        }
      } else if (_entry(model, close, bars, signalIndex)) {
        entry = bars[i].open;
        highestClose = close[signalIndex];
        stop = atr.isFinite ? entry - 2 * atr : 0;
        inPosition = true;
      }
      final equity = cash * (inPosition
          ? close[i] / (entry * (1 + cost)) : 1);
      if (equity > peak) peak = equity;
      final drawdown = equity / peak - 1;
      if (drawdown < maxDrawdown) maxDrawdown = drawdown;
    }
    if (inPosition) {
      final net = (bars.last.close * (1 - cost)) / (entry * (1 + cost));
      cash *= net;
      returns.add(net - 1);
      if (net > 1) wins++;
      trades++;
    }
    final grossWins = returns.where((r) => r > 0).fold(0.0, (a, b) => a + b);
    final grossLosses = -returns.where((r) => r < 0).fold(0.0, (a, b) => a + b);
    results.add(StrategyStats(
      model: model, trades: trades, wins: wins,
      totalReturn: (cash - 1) * 100,
      maxDrawdown: maxDrawdown * 100,
      profitFactor: grossLosses == 0
          ? (grossWins > 0 ? double.infinity : 0)
          : grossWins / grossLosses,
      exposure: exposureBars / (bars.length - 1) * 100,
    ));
  }
  return results;
}

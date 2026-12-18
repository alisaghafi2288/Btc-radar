/// Experimental, long-only BTC strategy research engine.
///
/// Signals are calculated from completed daily candles. Orders execute at the
/// next candle's open to avoid look-ahead bias. Fees and slippage are charged
/// on both entry and exit. This is a research baseline, not a live order system.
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

class _Trade {
  final double entry;
  double? exit;
  _Trade(this.entry);
  double get result => exit == null ? 0 : exit! / entry - 1;
}

double _mean(List<double> values, int end, int length) {
  if (end + 1 < length) return double.nan;
  var sum = 0.0;
  for (var i = end - length + 1; i <= end; i++) { sum += values[i]; }
  return sum / length;
}

double _ema(List<double> values, int end, int length) {
  if (end + 1 < length) return double.nan;
  final alpha = 2 / (length + 1);
  var value = values[0];
  for (var i = 1; i <= end; i++) { value = values[i] * alpha + value * (1 - alpha); }
  return value;
}

double _atr(List<DailyBar> bars, int end, int length) {
  if (end < length) return double.nan;
  var total = 0.0;
  for (var i = end - length + 1; i <= end; i++) {
    final prev = bars[i - 1].close;
    total += [bars[i].high - bars[i].low,
      (bars[i].high - prev).abs(), (bars[i].low - prev).abs()].reduce((a,b) => a > b ? a : b);
  }
  return total / length;
}

bool _crossUp(double a0, double b0, double a1, double b1) => a0 <= b0 && a1 > b1;

double _stochRsiK(List<double> close, int end) {
  // RSI(14), stochastic window 14, SMA(3) K. Uses only data through end.
  if (end < 32) return double.nan;
  final rsis = <double>[];
  for (var i = 14; i <= end; i++) {
    var gains = 0.0, losses = 0.0;
    for (var j = i - 13; j <= i; j++) {
      final d = close[j] - close[j - 1];
      if (d > 0) { gains += d; } else { losses -= d; }
    }
    rsis.add(losses == 0 ? 100 : 100 - 100 / (1 + gains / losses));
  }
  final raw = <double>[];
  for (var i = 13; i < rsis.length; i++) {
    final w = rsis.sublist(i - 13, i + 1);
    final lo = w.reduce((a,b) => a < b ? a : b);
    final hi = w.reduce((a,b) => a > b ? a : b);
    raw.add(hi == lo ? 50 : (rsis[i] - lo) / (hi - lo) * 100);
  }
  if (raw.length < 3) return double.nan;
  return (raw[raw.length-1] + raw[raw.length-2] + raw[raw.length-3]) / 3;
}

bool _entry(StrategyModel model, List<DailyBar> bars, int i) {
  final c = bars.map((b) => b.close).toList(growable: false);
  final p = c[i];
  final e50 = _ema(c, i, 50), e200 = _ema(c, i, 200);
  final momentum = i >= 84 ? p / c[i-84] - 1 : double.nan;
  final trend = p > e200 && e50 > e200;
  final breakout = i >= 55 && p > c.sublist(i-55, i).reduce((a,b) => a > b ? a : b);
  final k = _stochRsiK(c, i);
  final prevK = i > 0 ? _stochRsiK(c, i-1) : double.nan;
  switch (model) {
    case StrategyModel.buyHold: return i == 0;
    case StrategyModel.emaTrend: return trend && bars[i-1].close <= _ema(c, i-1, 50);
    case StrategyModel.twelveWeekMomentum: return momentum > 0 && (i < 85 || c[i-1] / c[i-85] - 1 <= 0);
    case StrategyModel.breakout55Exit20: return breakout;
    case StrategyModel.trendAtrRisk: return trend && momentum > 0 && _crossUp(prevK, 20, k, 20);
    case StrategyModel.adaptiveTrend: return trend && momentum > 0 && (breakout || _crossUp(prevK, 20, k, 20));
  }
}

bool _exit(StrategyModel model, List<DailyBar> bars, int i, double entry,
    double highest, double stop) {
  final c = bars.map((b) => b.close).toList(growable: false);
  final p = c[i];
  if (model == StrategyModel.buyHold) return false;
  if (model == StrategyModel.emaTrend) return p < _ema(c, i, 50);
  if (model == StrategyModel.twelveWeekMomentum) return i >= 84 && p < c[i-84];
  if (model == StrategyModel.breakout55Exit20) {
    return i >= 20 && p < c.sublist(i-20, i).reduce((a,b) => a < b ? a : b);
  }
  if (model == StrategyModel.trendAtrRisk || model == StrategyModel.adaptiveTrend) {
    return p <= stop || (i >= 20 && p < c.sublist(i-20, i).reduce((a,b) => a < b ? a : b));
  }
  return false;
}

/// Runs six transparent baselines. [feeBps] and [slippageBps] are charged
/// independently on entry and exit. Requires at least 250 warm-up bars.
List<StrategyStats> compareStrategies(List<DailyBar> bars,
    {double feeBps = 10, double slippageBps = 5}) {
  if (bars.length < 250) return const [];
  final models = StrategyModel.values;
  final costs = (feeBps + slippageBps) / 10000;
  final results = <StrategyStats>[];
  for (final model in models) {
    var cash = 1.0, peak = 1.0, maxDd = 0.0, exposureBars = 0;
    var entry = 0.0, highest = 0.0, stop = 0.0, wins = 0, trades = 0;
    _Trade? trade;
    final tradeReturns = <double>[];
    for (var i = 1; i < bars.length; i++) {
      final prior = bars[i-1];
      final atr = _atr(bars, i-1, 14);
      if (trade != null) {
        exposureBars++;
        highest = highest > prior.close ? highest : prior.close;
        if ((model == StrategyModel.trendAtrRisk || model == StrategyModel.adaptiveTrend) && atr.isFinite) {
          final trail = highest - 2 * atr;
          if (trail > stop) stop = trail;
        }
        // Conservative intrabar handling: if stop touched, assume stop fill.
        final stopHit = (model == StrategyModel.trendAtrRisk || model == StrategyModel.adaptiveTrend) && bars[i].low <= stop;
        final shouldExit = stopHit || _exit(model, bars, i-1, entry, highest, stop);
        if (shouldExit) {
          final fill = stopHit ? (bars[i].open < stop ? bars[i].open : stop) : bars[i].open;
          final net = (fill * (1-costs)) / (entry * (1+costs));
          cash *= net;
          trade.exit = fill;
          tradeReturns.add(net - 1);
          if (net > 1) wins++;
          trades++;
          trade = null;
        }
      } else if (_entry(model, bars, i-1)) {
        entry = bars[i].open * (1 + costs);
        highest = bars[i-1].close;
        stop = atr.isFinite ? entry - 2 * atr : 0;
        trade = _Trade(entry);
      }
      final equity = cash * (trade == null ? 1 : bars[i].close / entry);
      if (equity > peak) peak = equity;
      final dd = equity / peak - 1;
      if (dd < maxDd) maxDd = dd;
    }
    if (trade != null) {
      final last = bars.last.close;
      final net = (last * (1-costs)) / entry;
      cash *= net;
      trades++;
      if (net > 1) wins++;
      tradeReturns.add(net - 1);
    }
    final grossWins = tradeReturns.where((x) => x > 0).fold(0.0, (a,b) => a+b);
    final grossLoss = -tradeReturns.where((x) => x < 0).fold(0.0, (a,b) => a+b);
    results.add(StrategyStats(model: model, trades: trades, wins: wins,
      totalReturn: (cash - 1) * 100, maxDrawdown: maxDd * 100,
      profitFactor: grossLoss == 0 ? (grossWins > 0 ? double.infinity : 0) : grossWins/grossLoss,
      exposure: exposureBars / (bars.length-1) * 100));
  }
  return results;
}

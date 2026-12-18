/// Experimental six-model BTC strategy research engine.
///
/// Uses completed daily candles only. Signals are evaluated at a candle close;
/// orders execute at the following candle open. Long-only, fully invested,
/// no leverage. Costs are charged on entry and exit.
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

double _ema(List<double> x, int end, int period) {
  if (end + 1 < period) return double.nan;
  // Seed with the first period's SMA, then use the standard EMA recursion.
  var value = 0.0;
  for (var i = 0; i < period; i++) { value += x[i]; }
  value /= period;
  final alpha = 2 / (period + 1);
  for (var i = period; i <= end; i++) {
    value = alpha * x[i] + (1 - alpha) * value;
  }
  return value;
}

double _atr(List<DailyBar> bars, int end, int period) {
  if (end < period) return double.nan;
  var value = 0.0;
  for (var i = 1; i <= period; i++) {
    final prev = bars[i - 1].close;
    value += [bars[i].high - bars[i].low,
      (bars[i].high - prev).abs(), (bars[i].low - prev).abs()]
      .reduce((a,b) => a > b ? a : b);
  }
  value /= period;
  for (var i = period + 1; i <= end; i++) {
    final prev = bars[i - 1].close;
    final tr = [bars[i].high - bars[i].low,
      (bars[i].high - prev).abs(), (bars[i].low - prev).abs()]
      .reduce((a,b) => a > b ? a : b);
    value = (value * (period - 1) + tr) / period;
  }
  return value;
}

List<double?> _wilderRsi(List<double> close, int period) {
  final out = List<double?>.filled(close.length, null);
  if (close.length <= period) return out;
  var gain = 0.0, loss = 0.0;
  for (var i = 1; i <= period; i++) {
    final d = close[i] - close[i-1];
    if (d > 0) { gain += d; } else { loss -= d; }
  }
  gain /= period; loss /= period;
  double value() => loss == 0 ? (gain == 0 ? 50 : 100)
      : 100 - 100 / (1 + gain / loss);
  out[period] = value();
  for (var i = period + 1; i < close.length; i++) {
    final d = close[i] - close[i-1];
    gain = (gain * (period - 1) + (d > 0 ? d : 0)) / period;
    loss = (loss * (period - 1) + (d < 0 ? -d : 0)) / period;
    out[i] = value();
  }
  return out;
}

List<double?> _stochK(List<double> close) {
  const p = 14;
  final rsi = _wilderRsi(close, p);
  final raw = List<double?>.filled(close.length, null);
  for (var i = p * 2 - 1; i < close.length; i++) {
    final w = rsi.sublist(i-p+1, i+1).whereType<double>().toList();
    if (w.length != p) continue;
    final lo = w.reduce((a,b) => a < b ? a : b);
    final hi = w.reduce((a,b) => a > b ? a : b);
    raw[i] = hi == lo ? 50 : (rsi[i]! - lo) / (hi - lo) * 100;
  }
  final k = List<double?>.filled(close.length, null);
  for (var i = 2; i < close.length; i++) {
    final w = [raw[i], raw[i-1], raw[i-2]];
    if (w.every((v) => v != null)) {
      k[i] = w.cast<double>().reduce((a,b) => a+b) / 3;
    }
  }
  return k;
}

bool _crossUp(double? a, double? b, double level) =>
    a != null && b != null && a <= level && b > level;

bool _entry(StrategyModel model, List<double> c, List<DailyBar> bars,
    List<double?> k, int i) {
  final ema50 = _ema(c, i, 50), ema200 = _ema(c, i, 200);
  final momentum = i >= 84 ? c[i] / c[i-84] - 1 : double.nan;
  final trend = c[i] > ema200 && ema50 > ema200;
  final breakout = i >= 55 &&
      c[i] > c.sublist(i-55, i).reduce((a,b) => a > b ? a : b);
  final stochUp = i > 0 && _crossUp(k[i-1], k[i], 20);
  switch (model) {
    case StrategyModel.buyHold: return i == 0;
    case StrategyModel.emaTrend:
      return trend && c[i-1] <= _ema(c, i-1, 50);
    case StrategyModel.twelveWeekMomentum:
      return momentum > 0 && (i < 85 || c[i-1] / c[i-85] - 1 <= 0);
    case StrategyModel.breakout55Exit20: return breakout;
    case StrategyModel.trendAtrRisk: return trend && momentum > 0 && stochUp;
    case StrategyModel.adaptiveTrend:
      return trend && momentum > 0 && (breakout || stochUp);
  }
}

bool _exit(StrategyModel model, List<double> c, int i, double stop) {
  switch (model) {
    case StrategyModel.buyHold: return false;
    case StrategyModel.emaTrend: return c[i] < _ema(c, i, 50);
    case StrategyModel.twelveWeekMomentum:
      return i >= 84 && c[i] < c[i-84];
    case StrategyModel.breakout55Exit20:
      return i >= 20 && c[i] < c.sublist(i-20, i).reduce((a,b) => a < b ? a : b);
    case StrategyModel.trendAtrRisk:
    case StrategyModel.adaptiveTrend:
      return c[i] <= stop || (i >= 20 &&
        c[i] < c.sublist(i-20, i).reduce((a,b) => a < b ? a : b));
  }
}

/// Compare six long-only models. Signals use closed bars and next-open fills.
/// Default costs are 10 bps fee + 5 bps slippage per side.
List<StrategyStats> compareStrategies(List<DailyBar> bars,
    {double feeBps = 10, double slippageBps = 5}) {
  if (bars.length < 250) return const [];
  for (var i=0; i<bars.length; i++) {
    final b=bars[i];
    if (![b.open,b.high,b.low,b.close].every((v)=>v.isFinite && v>0) ||
        b.high < b.low || b.high < b.open || b.high < b.close ||
        b.low > b.open || b.low > b.close ||
        (i>0 && !b.time.isAfter(bars[i-1].time))) {
      throw ArgumentError('Invalid or non-chronological OHLC bar at index $i');
    }
  }
  if (feeBps < 0 || slippageBps < 0) {
    throw ArgumentError('Costs cannot be negative');
  }
  final c=bars.map((b)=>b.close).toList(growable:false);
  final k=_stochK(c);
  final cost=(feeBps+slippageBps)/10000;
  final out=<StrategyStats>[];
  for (final model in StrategyModel.values) {
    var equity=1.0, peak=1.0, maxDd=0.0;
    var invested=false, entry=0.0, highClose=0.0, stop=0.0;
    var trades=0, wins=0, exposure=0;
    var grossWin=0.0, grossLoss=0.0;
    var entryIndex=0;
    for (var i=1; i<bars.length; i++) {
      final signal=i-1;
      final atr=_atr(bars, signal, 14);
      if (invested) {
        exposure++;
        highClose=highClose>c[signal]?highClose:c[signal];
        final riskModel=model==StrategyModel.trendAtrRisk ||
            model==StrategyModel.adaptiveTrend;
        if (riskModel && atr.isFinite) {
          final nextStop=highClose-2*atr;
          if (nextStop>stop) stop=nextStop;
        }
        final stopHit=riskModel && bars[i].low<=stop;
        final exit=stopHit || _exit(model,c,signal,stop);
        if (exit) {
          final fill=stopHit && bars[i].open>=stop ? stop :
              (stopHit ? bars[i].open : bars[i].open);
          final net=(fill*(1-cost))/(entry*(1+cost));
          equity*=net; trades++;
          if(net>1){wins++;grossWin+=net-1;}else{grossLoss+=1-net;}
          invested=false;
        }
      } else if (_entry(model,c,bars,k,signal)) {
        entry=bars[i].open; entryIndex=i;
        highClose=c[signal];
        stop=atr.isFinite ? entry-2*atr : 0;
        invested=true;
        final riskModel=model==StrategyModel.trendAtrRisk ||
            model==StrategyModel.adaptiveTrend;
        // The entry day's low is observable after the open fill. Include it.
        if (riskModel && bars[i].low<=stop) {
          final fill=bars[i].open<stop?bars[i].open:stop;
          final net=(fill*(1-cost))/(entry*(1+cost));
          equity*=net; trades++;
          if(net>1){wins++;grossWin+=net-1;}else{grossLoss+=1-net;}
          invested=false;
        }
      }
      final marked=invested
          ? equity*(c[i]/(entry*(1+cost))) : equity;
      if(marked>peak) peak=marked;
      final dd=marked/peak-1;
      if(dd<maxDd) maxDd=dd;
    }
    if(invested) {
      final net=(bars.last.close*(1-cost))/(entry*(1+cost));
      equity*=net; trades++;
      if(net>1){wins++;grossWin+=net-1;}else{grossLoss+=1-net;}
    }
    out.add(StrategyStats(model:model,trades:trades,wins:wins,
      totalReturn:(equity-1)*100,maxDrawdown:maxDd*100,
      profitFactor:grossLoss==0?(grossWin>0?double.infinity:0):grossWin/grossLoss,
      exposure:exposure/(bars.length-1)*100));
  }
  return out;
}

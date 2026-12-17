
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
// Flutter's current stable SDK still requires Material widgets from this library.
// Keep the compatibility import while suppressing its deprecation info diagnostic.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

void main() => runApp(const App());

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'BTC Radar by Ali Saghafi',
    theme: ThemeData(
      brightness: Brightness.dark, useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xff070a0f),
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xfff2a900), brightness: Brightness.dark),
    ),
    home: const Home(),
  );
}

class Market {
  final double price, change;
  final List<double> opens;
  final List<double> prices;
  final List<double> volumes;
  final List<double> highs, lows;
  final DateTime lastCandleCloseUtc;
  // Current forming OHLCV is held separately from immutable completed history.
  final double? liveOpen, liveHigh, liveLow, liveClose, liveVolume;
  final DateTime? liveCandleOpenUtc;
  Market(this.price, this.change, this.opens, this.prices, this.volumes,
      this.highs, this.lows, this.lastCandleCloseUtc,
      {this.liveOpen, this.liveHigh, this.liveLow, this.liveClose,
       this.liveVolume, this.liveCandleOpenUtc});

  // Unified live series: completed history plus exactly one current candle.
  // Every refresh replaces this last point; it never duplicates or drops it.
  List<double> get analysisOpens => liveOpen == null ? opens : [...opens, liveOpen!];
  List<double> get analysisHighs => liveHigh == null ? highs : [...highs, liveHigh!];
  List<double> get analysisLows => liveLow == null ? lows : [...lows, liveLow!];
  List<double> get analysisPrices => liveClose == null ? prices : [...prices, liveClose!];
  List<double> get analysisVolumes => liveVolume == null ? volumes : [...volumes, liveVolume!];
}

// ---------- Technical indicators ----------

double sma(List<double> x, int n) {
  n = math.min(n, x.length).toInt();
  return x.sublist(x.length - n).reduce((a, b) => a + b) / n;
}

List<double> emaSeries(List<double> x, int n) {
  final k = 2 / (n + 1);
  final out = <double>[x.first];
  for (int i = 1; i < x.length; i++) {
    out.add(x[i] * k + out[i - 1] * (1 - k));
  }
  return out;
}

// Wilder RSI series, aligned to input candle indices.
List<double?> rsiSeries(List<double> prices, int period) {
  final out = List<double?>.filled(prices.length, null);
  if (period <= 0 || prices.length <= period) return out;
  double averageGain = 0, averageLoss = 0;
  for (int i = 1; i <= period; i++) {
    final change = prices[i] - prices[i - 1];
    if (change > 0) { averageGain += change; } else { averageLoss -= change; }
  }
  averageGain /= period;
  averageLoss /= period;
  double current() {
    if (averageGain == 0 && averageLoss == 0) return 50;
    if (averageLoss == 0) return 100;
    if (averageGain == 0) return 0;
    return 100 - 100 / (1 + averageGain / averageLoss);
  }
  out[period] = current();
  for (int i = period + 1; i < prices.length; i++) {
    final change = prices[i] - prices[i - 1];
    final gain = change > 0 ? change : 0.0;
    final loss = change < 0 ? -change : 0.0;
    averageGain = (averageGain * (period - 1) + gain) / period;
    averageLoss = (averageLoss * (period - 1) + loss) / period;
    out[i] = current();
  }
  return out;
}

double rsi(List<double> x, int n) =>
    x.length <= n ? 50 : (rsiSeries(x, n).last ?? 50);

class StochRsiData {
  final List<double> k;
  final List<double> d;
  StochRsiData(this.k, this.d);
}

StochRsiData stochasticRsi(List<double> prices) {
  const period = 14;
  if (prices.length < 32) return StochRsiData([], []);
  final rsis = rsiSeries(prices, period);
  final raw = <double>[];
  // A 14-value Wilder RSI window first becomes available at candle 27.
  for (int i = period * 2 - 1; i < prices.length; i++) {
    final window = rsis.sublist(i - period + 1, i + 1)
        .whereType<double>().toList();
    if (window.length != period) continue;
    final low = window.reduce(math.min), high = window.reduce(math.max);
    raw.add(high == low ? 50 : (rsis[i]! - low) / (high - low) * 100);
  }
  final k = <double>[];
  for (int i = 2; i < raw.length; i++) {
    k.add(raw.sublist(i - 2, i + 1).reduce((a,b) => a+b) / 3);
  }
  final d = <double>[];
  for (int i = 2; i < k.length; i++) {
    d.add(k.sublist(i - 2, i + 1).reduce((a,b) => a+b) / 3);
  }
  return StochRsiData(k.sublist(k.length - d.length), d);
}


// Commodity Channel Index using the standard typical price: (high + low + close) / 3.
List<double> cciSeries(List<double> prices, [int period = 20]) {
  if (prices.length < period) return [];
  final out = <double>[];
  for (int i = period - 1; i < prices.length; i++) {
    final window = prices.sublist(i - period + 1, i + 1);
    final mean = window.reduce((a, b) => a + b) / period;
    final meanDeviation = window
        .map((v) => (v - mean).abs())
        .reduce((a, b) => a + b) / period;
    out.add(meanDeviation == 0 ? 0 : (prices[i] - mean) / (0.015 * meanDeviation));
  }
  return out;
}

// MACD: returns (macd line, signal line, histogram) for the latest point
class Macd {
  final double macd, signal, hist;
  Macd(this.macd, this.signal, this.hist);
}

Macd macd(List<double> x) {
  if (x.length < 35) return Macd(0, 0, 0);
  final ema12 = emaSeries(x, 12);
  final ema26 = emaSeries(x, 26);
  final macdLine = <double>[];
  for (int i = 0; i < x.length; i++) {
    macdLine.add(ema12[i] - ema26[i]);
  }
  final signalLine = emaSeries(macdLine, 9);
  final m = macdLine.last, s = signalLine.last;
  return Macd(m, s, m - s);
}

// Volume trend: ratio of recent avg volume to longer avg volume
double volumeTrend(List<double> v) {
  if (v.length < 30) return 1.0;
  final recent = sma(v, 7);
  final base = sma(v, 30);
  if (base == 0) return 1.0;
  return recent / base;
}

// Bollinger Band position: where price sits within band, 0 = lower, 1 = upper
double bollingerPosition(List<double> x, int n) {
  if (x.length < n) return 0.5;
  final window = x.sublist(x.length - n);
  final mean = window.reduce((a, b) => a + b) / n;
  final variance = window.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / n;
  final sd = math.sqrt(variance);
  if (sd == 0) return 0.5;
  final upper = mean + 2 * sd;
  final lower = mean - 2 * sd;
  final p = x.last;
  return ((p - lower) / (upper - lower)).clamp(0.0, 1.0);
}

// ---------- Composite radar score ----------

class ScoreBreakdown {
  final double score;
  final double trendComponent, rsiComponent, drawdownComponent, macdComponent, volumeComponent, bollingerComponent;
  ScoreBreakdown(this.score, this.trendComponent, this.rsiComponent,
      this.drawdownComponent, this.macdComponent, this.volumeComponent, this.bollingerComponent);
}

ScoreBreakdown radarScore(List<double> x, List<double> v) {
  if (x.length < 200) {
    return ScoreBreakdown(50, 0, 0, 0, 0, 0, 0);
  }
  final p = x.last, s50 = sma(x, 50), s200 = sma(x, 200), rr = rsi(x, 14);
  final year = x.length > 365 ? x.sublist(x.length - 365) : x;
  final high = year.reduce(math.max);
  final dd = p / high - 1;
  final m = macd(x);
  final volT = volumeTrend(v);
  final bbPos = bollingerPosition(x, 20);

  double base = 50;
  // Score semantics: 0 = strongest bottom/accumulation bias; 100 = strongest
  // overheated/top-risk bias. Every component below follows that same direction.
  // Trading above long/medium moving averages raises top-risk; trading below lowers it.
  final trendComp = (((p / s200 - 1) * 55).clamp(-22, 22) +
      ((p / s50 - 1) * 18).clamp(-10, 10)).toDouble();
  // High RSI is an overbought/top-risk condition; low RSI lowers the score.
  final rsiComp = ((rr - 50) * .42).clamp(-15, 15).toDouble();
  // Near the yearly high raises top-risk; a deep drawdown lowers it.
  final ddComp = ((dd + .15) * 22).clamp(-8, 10).toDouble();
  // Positive MACD histogram raises top-risk; negative momentum lowers it.
  final macdComp = ((m.hist / (p * 0.01)) * 6).clamp(-8.0, 8.0).toDouble();
  // Volume is confirmation, not direction by itself. Expansion amplifies the
  // sign of MACD momentum rather than blindly pushing every market higher.
  final momentumDirection = m.hist == 0 ? 0.0 : m.hist.sign;
  final volComp = ((volT - 1) * 6 * momentumDirection)
      .clamp(-6.0, 6.0).toDouble();
  // Near the lower Bollinger band lowers top-risk; near the upper band raises it.
  final bbComp = ((bbPos - 0.5) * 20).clamp(-10.0, 10.0).toDouble();

  double s = base + trendComp + rsiComp + ddComp + macdComp + volComp + bbComp;
  s = s.clamp(0, 100).toDouble();
  return ScoreBreakdown(s, trendComp, rsiComp, ddComp, macdComp, volComp, bbComp);
}

String state(int s) {
  if (s <= 20) return 'DEEP BOTTOM WATCH';
  if (s <= 35) return 'ACCUMULATION';
  if (s <= 55) return 'NEUTRAL';
  if (s <= 70) return 'DISTRIBUTION WATCH';
  if (s <= 85) return 'HIGH TOP RISK';
  return 'EXTREME TOP RISK';
}

String action(int s) {
  if (s <= 25) return 'Strong buy zone forming; consider staged entries.';
  if (s <= 35) return 'Watch for staged buying and confirmation.';
  if (s >= 85) return 'Extreme risk; consider staged profit-taking now.';
  if (s >= 78) return 'Risk is elevated; consider staged profit-taking.';
  return 'Wait for stronger confirmation.';
}

// ---------- API ----------

class Api {
  // Binance public market endpoints; no API key is required.
  static const base = 'https://api.binance.com/api/v3';

  Future<http.Response> _get(String path, Map<String, String> params) async {
    final uri = Uri.parse('$base$path').replace(queryParameters: params);
    try {
      return await http.get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 20));
    } catch (e) {
      throw Exception('Network connection failed: $e');
    }
  }

  Future<List<double>> loadCloses(String interval) async {
    final response = await _get('/klines', {
      'symbol': 'BTCUSDT', 'interval': interval, 'limit': '300',
    });
    if (response.statusCode != 200) {
      throw Exception('Stoch RSI data error: HTTP ${response.statusCode}');
    }
    final candles = jsonDecode(response.body) as List;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    // Include the in-progress candle as the final point for live Stoch RSI.
    // It is refreshed in place on every poll, not accumulated as duplicates.
    final currentAndClosed = candles.where((c) => (c[0] as num).toInt() <= nowMs).toList();
    return currentAndClosed.map((c) {
      final value = c[4];
      return value is num ? value.toDouble() : double.parse(value.toString());
    }).toList();
  }


  Future<ElliottDailyReading> loadElliottDaily() async {
    final response = await http.get(
      Uri.parse('https://elliottcount.com/elliott-wave/bitcoin/'),
      headers: const {'Accept': 'text/html'},
    ).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw Exception('ElliottCount source returned HTTP ${response.statusCode}');
    }
    var page = response.body
        .replaceAll(RegExp(r'<[^>]*>'), ' ')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll(RegExp(r'\s+'), ' ');
    final waveMatch = RegExp(r'Daily\s+Wave\s+([A-C0-9]+)\s+(up|down)', caseSensitive: false).firstMatch(page);
    final checkedMatch = RegExp(r'Checked\s+(\d{1,2}\s+\w+\s+\d{4},\s+\d{2}:\d{2}\s+UTC)', caseSensitive: false).firstMatch(page);
    if (waveMatch == null || checkedMatch == null) {
      throw Exception('Could not read the daily wave count or its update time from ElliottCount.');
    }
    return ElliottDailyReading(waveMatch.group(1)!, waveMatch.group(2)!.toLowerCase(), checkedMatch.group(1)!);
  }

  Future<Market> load() async {
    final results = await Future.wait([
      _get('/ticker/24hr', {'symbol': 'BTCUSDT'}),
      _get('/klines', {
        'symbol': 'BTCUSDT',
        'interval': '1d',
        'limit': '730',
      }),
    ]);

    for (final response in results) {
      if (response.statusCode != 200) {
        throw Exception('Binance API error: HTTP ${response.statusCode}. Please check connection or try again later.');
      }
    }

    final ticker = jsonDecode(results[0].body) as Map<String, dynamic>;
    final rawCandles = jsonDecode(results[1].body) as List;
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    // Completed history stays intact; Market.analysis* appends the current
    // forming OHLCV candle for live indicator and signal calculations.
    final candles = rawCandles
        .where((c) => (c[6] as num).toInt() < nowMs)
        .toList();
    // Keep the currently-forming daily candle separately for display only.
    // Binance kline fields: open time, open, high, low, close, volume, close time.
    final liveIndex = rawCandles.lastIndexWhere((c) =>
        (c[0] as num).toInt() <= nowMs && (c[6] as num).toInt() >= nowMs);
    final liveCandle = liveIndex >= 0 ? rawCandles[liveIndex] : null;
    if (candles.isEmpty) {
      throw Exception('Binance returned no completed daily candles.');
    }

    double parseNumber(dynamic value) {
      if (value is num) return value.toDouble();
      return double.parse(value.toString());
    }

    final opens = candles.map((c) => parseNumber(c[1])).toList();
    final prices = candles.map((c) => parseNumber(c[4])).toList();
    final volumes = candles.map((c) => parseNumber(c[5])).toList();
    final highs = candles.map((c) => parseNumber(c[2])).toList();
    final lows = candles.map((c) => parseNumber(c[3])).toList();

    return Market(
      parseNumber(ticker['lastPrice']),
      parseNumber(ticker['priceChangePercent']),
      opens,
      prices,
      volumes,
      highs,
      lows,
      DateTime.fromMillisecondsSinceEpoch(
          (candles.last[6] as num).toInt(), isUtc: true),
      liveOpen: liveCandle == null ? null : parseNumber(liveCandle[1]),
      liveHigh: liveCandle == null ? null : parseNumber(liveCandle[2]),
      liveLow: liveCandle == null ? null : parseNumber(liveCandle[3]),
      liveClose: liveCandle == null ? null : parseNumber(liveCandle[4]),
      liveVolume: liveCandle == null ? null : parseNumber(liveCandle[5]),
      liveCandleOpenUtc: liveCandle == null ? null :
          DateTime.fromMillisecondsSinceEpoch((liveCandle[0] as num).toInt(), isUtc: true),
    );
  }
}



// ---------- Daily divergence detection ----------
// All divergence calculations use DAILY candles only.
class DivergenceSignal {
  final String indicator, code, description;
  final int firstIndex, secondIndex;
  final bool bearish;
  DivergenceSignal(this.indicator, this.code, this.description,
      this.firstIndex, this.secondIndex, this.bearish);
}

List<double?> rsiAligned(List<double> prices, [int period = 4]) =>
    rsiSeries(prices, period);

List<double?> cciAligned(Market market) {
  final prices = market.analysisPrices;
  final highs = market.analysisHighs;
  final lows = market.analysisLows;
  final typical = <double>[
    for (int i = 0; i < prices.length; i++)
      (highs[i] + lows[i] + prices[i]) / 3,
  ];
  final raw = cciSeries(typical, 20);
  final out = List<double?>.filled(typical.length, null);
  for (int i = 0; i < raw.length; i++) {
    out[i + 19] = raw[i];
  }
  return out;
}

List<double?> stochKAligned(List<double> prices) {
  final data = stochasticRsi(prices);
  final out = List<double?>.filled(prices.length, null);
  // RSI(14), Stoch window(14), K smoothing(3), D smoothing(3).
  // The existing Stoch RSI output aligns its first K value to candle 31.
  for (int i = 0; i < data.k.length; i++) {
    final index = i + 31;
    if (index < out.length) out[index] = data.k[i];
  }
  return out;
}

List<int> _pricePivots(List<double> values, bool highs) {
  const radius = 2;
  final out = <int>[];
  // Confirmed historical pivots require candles on both sides.
  for (int i = radius; i < values.length - radius; i++) {
    bool pivot = true;
    for (int j = i - radius; j <= i + radius; j++) {
      if (j == i) continue;
      if (highs ? values[i] <= values[j] : values[i] >= values[j]) {
        pivot = false;
        break;
      }
    }
    if (pivot) out.add(i);
  }
  // Treat the current live candle as a provisional pivot candidate using
  // the two candles immediately before it. This can change until candle close.
  final live = values.length - 1;
  if (live >= radius) {
    bool provisional = true;
    for (int j = live - radius; j < live; j++) {
      if (highs ? values[live] <= values[j] : values[live] >= values[j]) {
        provisional = false;
        break;
      }
    }
    if (provisional) out.add(live);
  }
  return out;
}

int? _nearestOscillatorPivot(List<double?> values, int around, bool highs) {
  int? best;
  double? bestDistance;
  for (int i = math.max(2, around - 3).toInt(); i <= math.min(values.length - 1, around + 3).toInt(); i++) {
    final v = values[i];
    if (v == null) continue;
    bool pivot = true;
    final isLive = i == values.length - 1;
    final left = math.max(0, i - 2).toInt();
    final right = isLive ? i : math.min(values.length - 1, i + 2).toInt();
    for (int j = left; j <= right; j++) {
      if (j == i) continue;
      final other = values[j];
      if (other == null || (highs ? v <= other : v >= other)) {
        pivot = false;
        break;
      }
    }
    final distance = (i - around).abs().toDouble();
    if (pivot && (bestDistance == null || distance < bestDistance)) {
      best = i;
      bestDistance = distance;
    }
  }
  return best;
}

DivergenceSignal? _detectOne(String name, List<double> prices,
    List<double?> oscillator, bool highs) {
  final pivots = _pricePivots(prices, highs);
  if (pivots.length < 2) return null;
  // Compare only the two most recent price pivots; do not fall back to older pairs.
  final first = pivots[pivots.length - 2];
  final second = pivots.last;
  if (second - first < 5 || second - first > 90) return null;
  final oi1 = _nearestOscillatorPivot(oscillator, first, highs);
  final oi2 = _nearestOscillatorPivot(oscillator, second, highs);
  if (oi1 == null || oi2 == null || oi2 <= oi1) return null;
  final a = oscillator[oi1]!, b = oscillator[oi2]!;
  final priceA = prices[first], priceB = prices[second];
  if (highs) {
    if (priceB < priceA && b > a) {
      return DivergenceSignal(name, 'HD−', 'Hidden bearish divergence',
          first, second, true);
    }
    if (priceB > priceA && b < a) {
      return DivergenceSignal(name, 'RD−', 'Regular bearish divergence',
          first, second, true);
    }
  } else {
    if (priceB > priceA && b < a) {
      return DivergenceSignal(name, 'HD+', 'Hidden bullish divergence',
          first, second, false);
    }
    if (priceB < priceA && b > a) {
      return DivergenceSignal(name, 'RD+', 'Regular bullish divergence',
          first, second, false);
    }
  }
  return null;
}

List<DivergenceSignal> dailyDivergences(Market market) {
  final prices = market.analysisPrices;
  final signals = <DivergenceSignal>[];
  final indicators = <String, List<double?>>{
    'RSI (4)': rsiAligned(prices, 4),
    'CCI (20)': cciAligned(market),
    'Stoch RSI K': stochKAligned(prices),
  };
  for (final entry in indicators.entries) {
    final bearish = _detectOne(entry.key, prices, entry.value, true);
    final bullish = _detectOne(entry.key, prices, entry.value, false);
    if (bearish != null) signals.add(bearish);
    if (bullish != null) signals.add(bullish);
  }
  return signals;
}


class ElliottDailyReading {
  final String wave, direction, checked;
  ElliottDailyReading(this.wave, this.direction, this.checked);
}

// ---------- UI ----------

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final api = Api();
  Market? m;
  bool loading = true;
  String? error;
  String? stochError;
  List<double> stochPrices = [];
  ElliottDailyReading? elliottDaily;
  String? elliottError;
  String selectedInterval = '1d';
  bool stochLoading = false;
  Timer? _liveRefreshTimer;
  bool _liveRefreshing = false;
  final TransformationController _priceChartTransform = TransformationController();
  final TransformationController _elliottChartTransform = TransformationController();

  void _zoomChart(TransformationController controller, double factor) {
    final current = controller.value.getMaxScaleOnAxis();
    final next = (current * factor).clamp(1.0, 5.0).toDouble();
    controller.value = Matrix4.identity()..scaleByDouble(next, next, 1, 1);
  }

  void _resetChartZoom(TransformationController controller) {
    controller.value = Matrix4.identity();
  }

  @override
  void dispose() {
    _liveRefreshTimer?.cancel();
    _priceChartTransform.dispose();
    _elliottChartTransform.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    refresh();
    // Refresh ticker, live OHLCV and selected-timeframe indicator inputs.
    // The forming candle replaces its previous value on each poll.
    _liveRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _refreshLiveMarket();
    });
  }

  Future<void> _refreshLiveMarket() async {
    if (_liveRefreshing || !mounted) return;
    _liveRefreshing = true;
    try {
      final interval = selectedInterval;
      final results = await Future.wait([api.load(), api.loadCloses(interval)]);
      final latest = results[0] as Market;
      final latestStochPrices = results[1] as List<double>;
      if (mounted) {
        setState(() {
          m = latest;
          if (selectedInterval == interval) stochPrices = latestStochPrices;
        });
      }
    } catch (_) {
      // Keep the last valid chart and live candle visible during brief outages.
    } finally {
      _liveRefreshing = false;
    }
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    try {
      final x = await api.load();
      ElliottDailyReading? latestElliott;
      String? latestElliottError;
      try {
        latestElliott = await api.loadElliottDaily();
      } catch (e) {
        latestElliottError = e.toString().replaceFirst('Exception: ', '');
      }
      List<double> indicatorPrices = [];
      String? indicatorError;
      try {
        indicatorPrices = await api.loadCloses(selectedInterval);
      } catch (e) {
        indicatorError = e.toString().replaceFirst('Exception: ', '');
      }
      if (!mounted) return;
      setState(() {
        m = x;
        elliottDaily = latestElliott;
        elliottError = latestElliottError;
        stochPrices = indicatorPrices;
        stochError = indicatorError;
        loading = false;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  String usd(double n) => '\$${n.toStringAsFixed(0)}';

  Color scoreColor(int s) {
    if (s <= 35) return const Color(0xff4ade80);
    if (s <= 55) return const Color(0xfffacc15);
    if (s <= 70) return const Color(0xffff923c);
    return const Color(0xfff87171);
  }

  Widget card(Widget w) => Card(child: Padding(padding: const EdgeInsets.all(18), child: w));

  Widget metric(String a, String b, IconData i) => card(Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(i),
        const SizedBox(height: 8),
        Text(b, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w900)),
        Text(a, style: const TextStyle(color: Colors.white60, fontSize: 12))
      ]));

  Widget chart(Market market, {bool isElliott = false}) {
    final transform = isElliott ? _elliottChartTransform : _priceChartTransform;
    // Show up to 59 completed daily candles plus the current forming candle,
    // keeping the visible chart at 60 candles without dropping any history.
    final hasLiveCandle = market.liveOpen != null && market.liveHigh != null &&
        market.liveLow != null && market.liveClose != null;
    final n = math.min(hasLiveCandle ? 59 : 60, market.prices.length).toInt();
    final offset = market.prices.length - n;
    final candles = <CandlestickSpot>[
      for (int i = offset; i < market.prices.length; i++)
        CandlestickSpot(
          x: (i - offset).toDouble(),
          open: market.opens[i],
          high: market.highs[i],
          low: market.lows[i],
          close: market.prices[i],
        ),
    ];
    if (hasLiveCandle) {
      candles.add(CandlestickSpot(
        x: candles.length.toDouble(),
        open: market.liveOpen!,
        high: market.liveHigh!,
        low: market.liveLow!,
        close: market.liveClose!,
      ));
    }
    final lo = candles.map((c) => c.low).reduce(math.min);
    final hi = candles.map((c) => c.high).reduce(math.max);
    final span = math.max(1.0, hi - lo).toDouble();
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('BTC PRICE — LAST 60 DAYS • DAILY + LIVE CANDLE',
          style: TextStyle(letterSpacing: 1.2, fontSize: 12)),
      const SizedBox(height: 4),
      Text('Latest completed candle: ${market.lastCandleCloseUtc.toIso8601String().substring(0, 10)} UTC',
          style: const TextStyle(color: Colors.white54, fontSize: 10)),
      if (hasLiveCandle && market.liveCandleOpenUtc != null)
        Text('LIVE daily candle: ${market.liveCandleOpenUtc!.toIso8601String().substring(0, 10)} UTC • updates every 30 seconds',
            style: const TextStyle(color: Color(0xfff2a900), fontSize: 10, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.end, children: [
        IconButton(
          tooltip: 'Zoom in',
          visualDensity: VisualDensity.compact,
          onPressed: () => _zoomChart(transform, 1.25),
          icon: const Icon(Icons.add_circle_outline),
        ),
        IconButton(
          tooltip: 'Zoom out',
          visualDensity: VisualDensity.compact,
          onPressed: () => _zoomChart(transform, 0.8),
          icon: const Icon(Icons.remove_circle_outline),
        ),
        IconButton(
          tooltip: 'Reset zoom',
          visualDensity: VisualDensity.compact,
          onPressed: () => _resetChartZoom(transform),
          icon: const Icon(Icons.fit_screen),
        ),
      ]),
      LayoutBuilder(builder: (context, constraints) => SizedBox(
        height: 230,
        child: InteractiveViewer(
          transformationController: transform,
          minScale: 1,
          maxScale: 5,
          panEnabled: true,
          scaleEnabled: true,
          constrained: true,
          child: SizedBox(
            width: constraints.maxWidth,
            height: 230,
            child: CandlestickChart(CandlestickChartData(
              candlestickSpots: candles,
              minX: 0,
              maxX: math.max(1, candles.length - 1).toDouble(),
              minY: lo - span * .05,
              maxY: hi + span * .05,
              gridData: const FlGridData(show: false),
              titlesData: const FlTitlesData(show: false),
              borderData: FlBorderData(show: false),
              candlestickTouchData: CandlestickTouchData(
                enabled: true,
                touchTooltipData: CandlestickTouchTooltipData(
                  fitInsideHorizontally: true,
                  fitInsideVertically: true,
                ),
              ),
            )),
          ),
        ),
      )),
      const SizedBox(height: 8),
      const Text('Tap a candle to inspect Open / High / Low / Close • Green = bullish • Red = bearish',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }


  Widget elliottDailyPanel() {
    final reading = elliottDaily;
    final isDown = reading?.direction == 'down';
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('ELLIOTT WAVE — DAILY SOURCE COUNT',
          style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 12),
      if (reading != null) ...[
        Text('Current position: Wave ${reading.wave} ${reading.direction.toUpperCase()}',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900,
                color: isDown ? Colors.redAccent : Colors.greenAccent)),
        const SizedBox(height: 6),
        Text('Latest source check: ${reading.checked}',
            style: const TextStyle(color: Colors.white70, fontSize: 12)),
        const SizedBox(height: 8),
        const Text('This is the source analyst’s daily count, not an independently generated count by BTC Radar.',
            style: TextStyle(color: Colors.white54, fontSize: 11, height: 1.4)),
      ] else
        Text(elliottError ?? 'Loading the latest daily Elliott count...',
            style: const TextStyle(color: Colors.orangeAccent, fontSize: 12)),
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: () => refresh(),
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh daily Elliott count'),
      ),
      const SizedBox(height: 4),
      const SelectableText('Source: elliottcount.com/elliott-wave/bitcoin/',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }

  Widget rsiPanel() {
    if (m == null || m!.analysisPrices.length < 5) return const SizedBox.shrink();
    final values = rsiAligned(m!.analysisPrices, 4);
    final start = math.max(0, values.length - 60).toInt();
    final visible = values.sublist(start);
    final spots = <FlSpot>[
      for (int i = 0; i < visible.length; i++)
        if (visible[i] != null) FlSpot(i.toDouble(), visible[i]!),
    ];
    final current = visible.isNotEmpty ? visible.last : null;
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('RSI (4) — LAST 60 DAYS',
          style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      Text('Current RSI (4): ${current?.toStringAsFixed(1) ?? '--'}',
          style: const TextStyle(fontWeight: FontWeight.bold)),
      const SizedBox(height: 10),
      SizedBox(height: 155, child: LineChart(LineChartData(
        minX: 0,
        maxX: math.max(1, visible.length - 1).toDouble(),
        minY: 0,
        maxY: 100,
        gridData: const FlGridData(show: false),
        titlesData: const FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(horizontalLines: [
          HorizontalLine(y: 30, color: Colors.greenAccent.withValues(alpha: .7),
              strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: 70, color: Colors.redAccent.withValues(alpha: .7),
              strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: 50, color: Colors.white24, strokeWidth: 1),
        ]),
        lineBarsData: [
          LineChartBarData(
            spots: spots,
            isCurved: true,
            dotData: const FlDotData(show: false),
            barWidth: 1.8,
            color: const Color(0xff42d9f5),
          ),
        ],
      ))),
      const SizedBox(height: 6),
      const Text('RSI(4) line • 30 oversold • 70 overbought • Includes current live daily candle',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }

  Future<void> changeStochInterval(String interval) async {
    setState(() {
      selectedInterval = interval;
      stochLoading = true;
      stochError = null;
    });
    try {
      final prices = await api.loadCloses(interval);
      if (!mounted) return;
      setState(() { stochPrices = prices; stochLoading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        stochLoading = false;
        stochError = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Widget stochPanel() {
    final data = stochasticRsi(stochPrices);
    final hasData = data.k.isNotEmpty && data.d.isNotEmpty;
    final k = hasData ? data.k.last : 0.0;
    final d = hasData ? data.d.last : 0.0;
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        const Text('STOCH RSI (14, 14, 3, 3) — LAST 60 BARS',
            style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
        DropdownButton<String>(
          value: selectedInterval,
          dropdownColor: const Color(0xff171d27),
          underline: const SizedBox.shrink(),
          items: const [
            DropdownMenuItem(value: '15m', child: Text('15m')),
            DropdownMenuItem(value: '1h', child: Text('1H')),
            DropdownMenuItem(value: '4h', child: Text('4H')),
            DropdownMenuItem(value: '1d', child: Text('1D')),
          ],
          onChanged: stochLoading ? null : (v) { if (v != null) changeStochInterval(v); },
        ),
      ]),
      Row(children: [
        const Text('K ', style: TextStyle(color: Color(0xff42d9f5), fontWeight: FontWeight.bold)),
        Text(hasData ? k.toStringAsFixed(1) : '--'),
        const SizedBox(width: 18),
        const Text('D ', style: TextStyle(color: Color(0xffffb454), fontWeight: FontWeight.bold)),
        Text(hasData ? d.toStringAsFixed(1) : '--'),
        const Spacer(),
        if (stochLoading) const SizedBox(width: 15, height: 15,
            child: CircularProgressIndicator(strokeWidth: 2)),
      ]),
      const SizedBox(height: 12),
      if (stochError != null)
        Text(stochError!, style: const TextStyle(color: Colors.redAccent, fontSize: 12))
      else if (!hasData)
        const SizedBox(height: 120, child: Center(child: Text('Waiting for Stoch RSI data...')))
      else
        SizedBox(height: 155, child: LineChart(LineChartData(
          minY: 0, maxY: 100, minX: 0, maxX: (math.min(60, data.k.length) - 1).toDouble(),
          gridData: const FlGridData(show: false),
          titlesData: const FlTitlesData(show: false),
          borderData: FlBorderData(show: false),
          extraLinesData: ExtraLinesData(horizontalLines: [
            HorizontalLine(y: 20, color: Colors.white38, strokeWidth: 1, dashArray: [5, 4]),
            HorizontalLine(y: 80, color: Colors.white38, strokeWidth: 1, dashArray: [5, 4]),
            HorizontalLine(y: 50, color: Colors.white12, strokeWidth: 1),
          ]),
          lineBarsData: [
            LineChartBarData(
              spots: [for (int i=math.max(0, data.k.length - 60); i<data.k.length; i++) FlSpot((i - math.max(0, data.k.length - 60)).toDouble(), data.k[i])],
              isCurved: true, dotData: const FlDotData(show: false),
              barWidth: 1, color: const Color(0xff42d9f5)),
            LineChartBarData(
              spots: [for (int i=math.max(0, data.d.length - 60); i<data.d.length; i++) FlSpot((i - math.max(0, data.d.length - 60)).toDouble(), data.d[i])],
              isCurved: true, dotData: const FlDotData(show: false),
              barWidth: 1, color: const Color(0xffffb454)),
          ],
        ))),
      const SizedBox(height: 8),
      const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text('0', style: TextStyle(color: Colors.white38, fontSize: 10)),
        Text('20  Oversold', style: TextStyle(color: Colors.white54, fontSize: 10)),
        Text('80  Overbought', style: TextStyle(color: Colors.white54, fontSize: 10)),
        Text('100', style: TextStyle(color: Colors.white38, fontSize: 10)),
      ]),
      const SizedBox(height: 5),
      const Text('K = cyan  •  D = orange  •  Levels: 20 / 80 • Live selected-timeframe candle included',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }


  Widget cciPanel() {
    final livePrices = m?.analysisPrices ?? <double>[];
    final liveHighs = m?.analysisHighs ?? <double>[];
    final liveLows = m?.analysisLows ?? <double>[];
    final typical = m == null ? <double>[] : [
      for (int i = 0; i < livePrices.length; i++)
        (liveHighs[i] + liveLows[i] + livePrices[i]) / 3,
    ];
    final values = cciSeries(typical);
    if (values.isEmpty) {
      return card(const Text('CCI (20)\\nWaiting for daily data...'));
    }
    final current = values.last;
    final visible = values.length > 60
        ? values.sublist(values.length - 60)
        : values;
    double bound = 150;
    for (final v in visible) {
      bound = math.max(bound, v.abs()).toDouble();
    }
    bound = math.min(bound, 500).toDouble();
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('CCI (20) — LAST 60 DAYS',
          style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      Text('Current CCI: ${current.toStringAsFixed(1)}',
          style: TextStyle(fontWeight: FontWeight.bold,
              color: current >= 100 ? Colors.redAccent :
                     current <= -100 ? Colors.greenAccent : Colors.white)),
      const SizedBox(height: 12),
      SizedBox(height: 155, child: LineChart(LineChartData(
        minY: -bound, maxY: bound,
        minX: 0, maxX: (visible.length - 1).toDouble(),
        gridData: const FlGridData(show: false),
        titlesData: const FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(horizontalLines: [
          HorizontalLine(y: 100, color: Colors.redAccent.withValues(alpha: .65),
              strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: -100, color: Colors.greenAccent.withValues(alpha: .65),
              strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: 0, color: Colors.white24, strokeWidth: 1),
        ]),
        lineBarsData: [
          LineChartBarData(
            spots: [for (int i = 0; i < visible.length; i++)
              FlSpot(i.toDouble(), visible[i])],
            isCurved: false, dotData: const FlDotData(show: false),
            barWidth: 1.5, color: const Color(0xffb388ff)),
        ],
      ))),
      const SizedBox(height: 6),
      const Text('+100 Overbought  •  0 Neutral  •  -100 Oversold',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
      const SizedBox(height: 4),
      const Text('CCI uses typical price (high + low + close), 20 periods, including the live candle.',
          style: TextStyle(color: Colors.white38, fontSize: 10)),
    ]));
  }


  Widget divergencePanel() {
    final signals = m == null ? <DivergenceSignal>[] : dailyDivergences(m!);
    final names = ['RSI (4)', 'CCI (20)', 'Stoch RSI K'];
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('DIVERGENCE DETECTOR — DAILY',
          style: TextStyle(letterSpacing: 1.2, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 10),
      for (final name in names) ...[
        Builder(builder: (context) {
          final found = signals.where((s) => s.indicator == name).toList();
          final label = found.isEmpty ? 'None' : found.map((s) => s.code).join(' / ');
          final color = found.isEmpty ? Colors.white54 :
              found.any((s) => s.bearish) ? Colors.redAccent : Colors.greenAccent;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(name, style: const TextStyle(color: Colors.white70)),
              Text(label, style: TextStyle(fontWeight: FontWeight.bold, color: color)),
            ]),
          );
        }),
      ],
      const SizedBox(height: 6),
      const Text('Divergence checks include the live candle as a provisional swing candidate; signals may change before the daily close.',
          style: TextStyle(color: Colors.white38, fontSize: 10)),
    ]));
  }

  Widget factorRow(String label, double value) {
    final positive = value >= 0;
    final color = positive ? Colors.redAccent : Colors.greenAccent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: const TextStyle(color: Colors.white70)),
          Text('${positive ? '+' : ''}${value.toStringAsFixed(1)}', style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final breakdown = m == null ? null : radarScore(m!.analysisPrices, m!.analysisVolumes);
    final s = breakdown == null ? 50 : breakdown.score.round();
    final c = scoreColor(s);
    return Scaffold(
      appBar: AppBar(
          title: const Text('BTC Radar 5.9 by Ali Saghafi', style: TextStyle(fontWeight: FontWeight.w900)),
          actions: [IconButton(onPressed: loading ? null : refresh, icon: const Icon(Icons.refresh))]),
      body: RefreshIndicator(
          onRefresh: refresh,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (loading)
              const Padding(padding: EdgeInsets.only(top: 150), child: Center(child: CircularProgressIndicator()))
            else if (error != null)
              card(Column(children: [
                Text(error!, textAlign: TextAlign.center),
                const SizedBox(height: 12),
                FilledButton(onPressed: refresh, child: const Text('Retry'))
              ]))
            else if (m != null) ...[
              card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('BITCOIN / USD', style: TextStyle(letterSpacing: 2, fontSize: 12)),
                const SizedBox(height: 8),
                Text(usd(m!.price), style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w900)),
                Text('${m!.change >= 0 ? '+' : ''}${m!.change.toStringAsFixed(2)}% (24h)',
                    style: TextStyle(
                        color: m!.change >= 0 ? Colors.greenAccent : Colors.redAccent,
                        fontWeight: FontWeight.bold))
              ])),
              const SizedBox(height: 12),
              card(Column(children: [
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  const Text('RADAR SCORE', style: TextStyle(letterSpacing: 2)),
                  Text('$s/100', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900, color: c))
                ]),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: s / 100, minHeight: 13, valueColor: AlwaysStoppedAnimation<Color>(c)),
                const SizedBox(height: 14),
                Text(state(s), style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900, color: c)),
                const SizedBox(height: 6),
                Text(action(s), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70))
              ])),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: metric('Bottom-zone index', '${100 - s}', Icons.south_rounded)),
                const SizedBox(width: 10),
                Expanded(child: metric('Top-risk index', '$s', Icons.north_rounded))
              ]),
              const SizedBox(height: 12),
              card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('TECHNICAL FACTORS', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                const SizedBox(height: 10),
                Text('50D SMA: ${usd(sma(m!.analysisPrices, 50))}'),
                Text('200D SMA: ${usd(sma(m!.analysisPrices, 200))}'),
                Text('RSI(14): ${rsi(m!.analysisPrices, 14).toStringAsFixed(1)}'),
                Text('MACD histogram: ${macd(m!.analysisPrices).hist.toStringAsFixed(2)}'),
                Text('Volume trend (7d/30d): ${volumeTrend(m!.analysisVolumes).toStringAsFixed(2)}x'),
                Text('Bollinger position: ${(bollingerPosition(m!.analysisPrices, 20) * 100).toStringAsFixed(0)}%'),
              ])),
              if (breakdown != null) ...[
                const SizedBox(height: 12),
                card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('SCORE BREAKDOWN', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                  const SizedBox(height: 8),
                  const Text('Positive pushes toward sell risk, negative toward buy zone.',
                      style: TextStyle(color: Colors.white54, fontSize: 11)),
                  const SizedBox(height: 10),
                  factorRow('Trend (50/200 SMA)', breakdown.trendComponent),
                  factorRow('RSI(14)', breakdown.rsiComponent),
                  factorRow('Drawdown from 1y high', breakdown.drawdownComponent),
                  factorRow('MACD momentum', breakdown.macdComponent),
                  factorRow('Volume trend', breakdown.volumeComponent),
                  factorRow('Bollinger position', breakdown.bollingerComponent),
                ])),
              ],
              const SizedBox(height: 12),
              chart(m!),
              const SizedBox(height: 12),
              elliottDailyPanel(),
              const SizedBox(height: 12),
              divergencePanel(),
              const SizedBox(height: 12),
              rsiPanel(),
              const SizedBox(height: 12),
              stochPanel(),
              const SizedBox(height: 12),
              cciPanel(),
              const SizedBox(height: 12),
              card(const Text(
                  'SIGNAL RULES\n\n'
                  'BUY WATCH: score 35 or below\n'
                  'BUY CONFIRM CANDIDATE: score 25 or below\n'
                  'SELL WATCH: score 78 or above\n'
                  'SELL CONFIRM CANDIDATE: score 85 or above\n\n'
                  'The radar score is a heuristic index, not a statistically calibrated probability. '
                  'This standalone mode combines trend, momentum, volume and volatility '
                  'signals purely from market data. On-chain and ETF flow factors are not included.',
                  style: TextStyle(height: 1.5))),
              const SizedBox(height: 12),
              card(const Text(
                  'IMPORTANT\n\n'
                  'This is a decision-support tool, not a guaranteed prediction system or financial advice.',
                  style: TextStyle(color: Colors.white70, height: 1.5)))
            ]
          ])),
    );
  }
}


import 'dart:convert';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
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
  final List<double> prices;
  final List<double> volumes;
  final List<double> highs, lows;
  Market(this.price, this.change, this.prices, this.volumes, this.highs, this.lows);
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

double rsi(List<double> x, int n) {
  if (x.length <= n) return 50;
  double gains = 0, losses = 0;
  for (int i = x.length - n; i < x.length; i++) {
    final d = x[i] - x[i - 1];
    if (d > 0) gains += d; else losses -= d;
  }
  if (losses == 0) return 100;
  final rs = (gains / n) / (losses / n);
  return 100 - (100 / (1 + rs));
}

// Wilder-style rolling RSI values aligned to the source candle indexes.
List<double?> rsiSeries(List<double> prices, int period) {
  final out = List<double?>.filled(prices.length, null);
  if (prices.length <= period) return out;
  for (int i = period; i < prices.length; i++) {
    double gains = 0, losses = 0;
    for (int j = i - period + 1; j <= i; j++) {
      final delta = prices[j] - prices[j - 1];
      if (delta > 0) { gains += delta; } else { losses -= delta; }
    }
    if (losses == 0) {
      out[i] = gains == 0 ? 50 : 100;
    } else {
      final rs = (gains / period) / (losses / period);
      out[i] = 100 - 100 / (1 + rs);
    }
  }
  return out;
}

class StochRsiData {
  final List<double> k;
  final List<double> d;
  StochRsiData(this.k, this.d);
}

StochRsiData stochasticRsi(List<double> prices) {
  const period = 14;
  if (prices.length < 35) return StochRsiData([], []);
  final rsis = <double>[];
  for (int i = period; i < prices.length; i++) {
    double gains = 0, losses = 0;
    for (int j = i - period + 1; j <= i; j++) {
      final delta = prices[j] - prices[j - 1];
      if (delta > 0) { gains += delta; } else { losses -= delta; }
    }
    final gain = gains / period, loss = losses / period;
    rsis.add(gain == 0 && loss == 0 ? 50 : loss == 0 ? 100 : 100 - 100 / (1 + gain / loss));
  }
  final raw = <double>[];
  for (int i = period - 1; i < rsis.length; i++) {
    final w = rsis.sublist(i - period + 1, i + 1);
    final low = w.reduce(math.min), high = w.reduce(math.max);
    raw.add(high == low ? 50 : (rsis[i] - low) / (high - low) * 100);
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

List<double?> alignedCci(List<double> typical, [int period = 20]) {
  final out = List<double?>.filled(typical.length, null);
  final values = cciSeries(typical, period);
  for (int i = 0; i < values.length; i++) out[i + period - 1] = values[i];
  return out;
}

class DivergenceResult {
  final String code;
  final String detail;
  const DivergenceResult(this.code, this.detail);
}

List<int> _confirmedPivots(List<double> values, bool lows, {int left = 3, int right = 3}) {
  final found = <int>[];
  for (int i = left; i < values.length - right; i++) {
    bool pivot = true;
    for (int j = i - left; j <= i + right; j++) {
      if (j == i) continue;
      if (lows ? values[i] >= values[j] : values[i] <= values[j]) {
        pivot = false;
        break;
      }
    }
    if (pivot) found.add(i);
  }
  return found;
}

DivergenceResult detectDivergence(
    List<double> priceHighs, List<double> priceLows, List<double?> indicator) {
  final n = math.min(math.min(priceHighs.length, priceLows.length), indicator.length).toInt();
  if (n < 20) return const DivergenceResult('—', 'Insufficient data');
  final highs = _confirmedPivots(priceHighs.sublist(0, n), false);
  final lows = _confirmedPivots(priceLows.sublist(0, n), true);
  DivergenceResult? bearish, bullish;

  if (highs.length >= 2) {
    final a = highs[highs.length - 2], b = highs.last;
    final ia = indicator[a], ib = indicator[b];
    if (ia != null && ib != null) {
      if (priceHighs[b] > priceHighs[a] && ib < ia) {
        bearish = const DivergenceResult('RD−', 'Regular bearish');
      } else if (priceHighs[b] < priceHighs[a] && ib > ia) {
        bearish = const DivergenceResult('HD−', 'Hidden bearish');
      }
    }
  }
  if (lows.length >= 2) {
    final a = lows[lows.length - 2], b = lows.last;
    final ia = indicator[a], ib = indicator[b];
    if (ia != null && ib != null) {
      if (priceLows[b] < priceLows[a] && ib > ia) {
        bullish = const DivergenceResult('RD+', 'Regular bullish');
      } else if (priceLows[b] > priceLows[a] && ib < ia) {
        bullish = const DivergenceResult('HD+', 'Hidden bullish');
      }
    }
  }
  if (bearish != null && bullish != null) {
    return const DivergenceResult('Mixed', 'Bullish and bearish patterns both detected');
  }
  return bullish ?? bearish ?? const DivergenceResult('None', 'No confirmed divergence');
}

List<double?> alignStochK(List<double> prices) {
  final data = stochasticRsi(prices);
  final out = List<double?>.filled(prices.length, null);
  final start = prices.length - data.k.length;
  for (int i = 0; i < data.k.length; i++) out[start + i] = data.k[i];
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
  final trendComp = ( (-(p / s200 - 1) * 55).clamp(-22, 22) + (-(p / s50 - 1) * 18).clamp(-10, 10) ).toDouble();
  final rsiComp = ((50 - rr) * .42).clamp(-15, 15).toDouble();
  final ddComp = ((-dd - .15) * 22).clamp(-8, 10).toDouble();
  // MACD: negative histogram (bearish momentum) pushes score down (buy side), positive pushes up
  final macdComp = (-(m.hist / (p * 0.01)) * 6).clamp(-8.0, 8.0).toDouble();
  // Volume trend: rising volume on the move amplifies whichever direction we're leaning
  final volComp = ((volT - 1) * 10).clamp(-6.0, 6.0).toDouble();
  // Bollinger: near lower band pulls score down (buy zone), near upper band pushes up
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
    return candles.map((c) {
      final value = c[4];
      return value is num ? value.toDouble() : double.parse(value.toString());
    }).toList();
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
    final candles = jsonDecode(results[1].body) as List;
    if (candles.isEmpty) {
      throw Exception('Binance returned no daily candle data.');
    }

    double parseNumber(dynamic value) {
      if (value is num) return value.toDouble();
      return double.parse(value.toString());
    }

    final prices = candles.map((c) => parseNumber(c[4])).toList();
    final volumes = candles.map((c) => parseNumber(c[5])).toList();
    final highs = candles.map((c) => parseNumber(c[2])).toList();
    final lows = candles.map((c) => parseNumber(c[3])).toList();

    return Market(
      parseNumber(ticker['lastPrice']),
      parseNumber(ticker['priceChangePercent']),
      prices,
      volumes,
      highs,
      lows,
    );
  }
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
  String selectedInterval = '1d';
  bool stochLoading = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    try {
      final x = await api.load();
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

  Widget chart(List<double> x) {
    final n = math.min(180, x.length).toInt(), p = x.sublist(x.length - n);
    final lo = p.reduce(math.min), hi = p.reduce(math.max), span = math.max(1.0, hi - lo).toDouble();
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('180-DAY PRICE', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
      const SizedBox(height: 14),
      SizedBox(
          height: 180,
          child: LineChart(LineChartData(
            minY: lo - span * .05,
            maxY: hi + span * .05,
            gridData: const FlGridData(show: false),
            titlesData: const FlTitlesData(show: false),
            borderData: FlBorderData(show: false),
            lineBarsData: [
              LineChartBarData(
                spots: [for (int i = 0; i < p.length; i++) FlSpot(i.toDouble(), p[i])],
                isCurved: true,
                dotData: const FlDotData(show: false),
                barWidth: 2.5,
                color: const Color(0xfff2a900),
              )
            ],
          )))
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
        const Text('STOCH RSI (14, 14, 3, 3) — DAILY',
            style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
        const Text('1D', style: TextStyle(color: Colors.white60, fontWeight: FontWeight.bold)),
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
          minY: 0, maxY: 100, minX: 0, maxX: (data.k.length - 1).toDouble(),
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
              spots: [for (int i=0; i<data.k.length; i++) FlSpot(i.toDouble(), data.k[i])],
              isCurved: true, dotData: const FlDotData(show: false),
              barWidth: 1, color: const Color(0xff42d9f5)),
            LineChartBarData(
              spots: [for (int i=0; i<data.d.length; i++) FlSpot(i.toDouble(), data.d[i])],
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
      const Text('K = cyan  •  D = orange  •  Levels: 20 / 80',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }


  Widget cciPanel() {
  Widget rsi4Panel() {
    final values = m == null ? <double?>[] : rsiSeries(m!.prices, 4);
    final valid = values.whereType<double>().toList();
    if (valid.isEmpty) return card(const Text('RSI (4) — DAILY\\nWaiting for data...'));
    final current = valid.last;
    final visible = values.length > 180 ? values.sublist(values.length - 180) : values;
    final spots = <FlSpot>[];
    for (int i = 0; i < visible.length; i++) {
      final v = visible[i];
      if (v != null) spots.add(FlSpot(i.toDouble(), v));
    }
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('RSI (4) — DAILY', style: TextStyle(letterSpacing: 1.1, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      Text('Current RSI(4): ${current.toStringAsFixed(1)}',
          style: TextStyle(fontWeight: FontWeight.bold,
              color: current <= 30 ? Colors.greenAccent : current >= 70 ? Colors.redAccent : Colors.white)),
      const SizedBox(height: 10),
      SizedBox(height: 155, child: LineChart(LineChartData(
        minY: 0, maxY: 100, minX: 0, maxX: (visible.length - 1).toDouble(),
        gridData: const FlGridData(show: false),
        titlesData: const FlTitlesData(show: false),
        borderData: FlBorderData(show: false),
        extraLinesData: ExtraLinesData(horizontalLines: [
          HorizontalLine(y: 30, color: Colors.greenAccent.withValues(alpha: .7), strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: 70, color: Colors.redAccent.withValues(alpha: .7), strokeWidth: 1, dashArray: [5, 4]),
          HorizontalLine(y: 50, color: Colors.white24, strokeWidth: 1),
        ]),
        lineBarsData: [LineChartBarData(
          spots: spots, isCurved: true, dotData: const FlDotData(show: false),
          barWidth: 1.7, color: const Color(0xff42d9a8))],
      ))),
      const SizedBox(height: 6),
      const Text('RSI(4) line  •  Oversold 30  •  Overbought 70',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }

  Widget divergencePanel() {
    if (m == null) return const SizedBox.shrink();
    final typical = [for (int i = 0; i < m!.prices.length; i++)
      (m!.highs[i] + m!.lows[i] + m!.prices[i]) / 3];
    final rsi = rsiSeries(m!.prices, 4);
    final cci = alignedCci(typical, 20);
    final stochK = alignStochK(m!.prices);
    final results = <String, DivergenceResult>{
      'RSI (4)': detectDivergence(m!.highs, m!.lows, rsi),
      'CCI (20)': detectDivergence(m!.highs, m!.lows, cci),
      'Stoch RSI K': detectDivergence(m!.highs, m!.lows, stochK),
    };
    Color signalColor(String code) {
      if (code == 'RD+' || code == 'HD+') return Colors.greenAccent;
      if (code == 'RD−' || code == 'HD−') return Colors.redAccent;
      if (code == 'Mixed') return Colors.orangeAccent;
      return Colors.white70;
    }
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('DIVERGENCE DETECTOR — DAILY',
          style: TextStyle(letterSpacing: 1.2, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 5),
      const Text('Regular + hidden • confirmed swing pivots only',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
      const SizedBox(height: 12),
      for (final entry in results.entries) Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(entry.key, style: const TextStyle(fontWeight: FontWeight.w600)),
            Text(entry.value.detail, style: const TextStyle(color: Colors.white54, fontSize: 10)),
          ])),
          Text(entry.value.code, style: TextStyle(fontWeight: FontWeight.w900,
              fontSize: 16, color: signalColor(entry.value.code))),
        ]),
      ),
      const Divider(color: Colors.white12),
      const Text('RD+ / RD− = regular bullish / bearish   •   HD+ / HD− = hidden bullish / bearish',
          style: TextStyle(color: Colors.white54, fontSize: 10)),
    ]));
  }

  Widget cciPanel() {
    final typical = m == null ? <double>[] : [
      for (int i = 0; i < m!.prices.length; i++)
        (m!.highs[i] + m!.lows[i] + m!.prices[i]) / 3,
    ];
    final values = cciSeries(typical);
    if (values.isEmpty) {
      return card(const Text('CCI (20)\\nWaiting for daily data...'));
    }
    final current = values.last;
    final visible = values.length > 180
        ? values.sublist(values.length - 180)
        : values;
    double bound = 150;
    for (final v in visible) {
      bound = math.max(bound, v.abs()).toDouble();
    }
    bound = math.min(bound, 500).toDouble();
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('CCI (20) — DAILY',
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
      const Text('CCI uses the standard typical price (high + low + close) with a 20-day period.',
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
    final breakdown = m == null ? null : radarScore(m!.prices, m!.volumes);
    final s = breakdown == null ? 50 : breakdown.score.round();
    final c = scoreColor(s);
    return Scaffold(
      appBar: AppBar(
          title: const Text('BTC Radar 5.5 by Ali Saghafi', style: TextStyle(fontWeight: FontWeight.w900)),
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
                Expanded(child: metric('Bottom bias', '${100 - s}%', Icons.south_rounded)),
                const SizedBox(width: 10),
                Expanded(child: metric('Top risk', '$s%', Icons.north_rounded))
              ]),
              const SizedBox(height: 12),
              card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('TECHNICAL FACTORS', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                const SizedBox(height: 10),
                Text('50D SMA: ${usd(sma(m!.prices, 50))}'),
                Text('200D SMA: ${usd(sma(m!.prices, 200))}'),
                Text('RSI(14): ${rsi(m!.prices, 14).toStringAsFixed(1)}'),
                Text('MACD histogram: ${macd(m!.prices).hist.toStringAsFixed(2)}'),
                Text('Volume trend (7d/30d): ${volumeTrend(m!.volumes).toStringAsFixed(2)}x'),
                Text('Bollinger position: ${(bollingerPosition(m!.prices, 20) * 100).toStringAsFixed(0)}%'),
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
              chart(m!.prices),
              const SizedBox(height: 12),
              stochPanel(),
              const SizedBox(height: 12),
              cciPanel(),              rsi4Panel(),
              const SizedBox(height: 12),
              cciPanel(),
              const SizedBox(height: 12),
              divergencePanel(),
              const SizedBox(height: 12),
              card(const Text(
                  'SIGNAL RULES\n\n'
                  'BUY WATCH: score 35 or below\n'
                  'BUY CONFIRM CANDIDATE: score 25 or below\n'
                  'SELL WATCH: score 78 or above\n'
                  'SELL CONFIRM CANDIDATE: score 85 or above\n\n'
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

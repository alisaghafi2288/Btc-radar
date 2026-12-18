
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
// Flutter's current stable SDK still requires Material widgets from this library.
// Keep the compatibility import while suppressing its deprecation info diagnostic.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'adaptive_trend_engine.dart';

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


 
class BollingerBands {
  final List<double?> upper, middle, lower;
  const BollingerBands(this.upper, this.middle, this.lower);
}

// Population standard deviation, aligned one-for-one with the candle series.
BollingerBands bollingerBands(List<double> closes,
    [int period = 20, double multiplier = 2]) {
  final upper = List<double?>.filled(closes.length, null);
  final middle = List<double?>.filled(closes.length, null);
  final lower = List<double?>.filled(closes.length, null);
  if (period <= 0 || closes.length < period) {
    return BollingerBands(upper, middle, lower);
  }
  for (int i = period - 1; i < closes.length; i++) {
    final window = closes.sublist(i - period + 1, i + 1);
    final mean = window.reduce((a, b) => a + b) / period;
    final variance = window
        .map((v) => (v - mean) * (v - mean))
        .reduce((a, b) => a + b) / period;
    final deviation = math.sqrt(variance);
    middle[i] = mean;
    upper[i] = mean + multiplier * deviation;
    lower[i] = mean - multiplier * deviation;
  }
  return BollingerBands(upper, middle, lower);
}


// Ichimoku Cloud (standard 9/26/52). Cloud values are aligned to the
// candle where they are displayed: Span A/B are shifted 26 candles forward.
class IchimokuData {
  final List<double?> tenkan, kijun, spanA, spanB;
  const IchimokuData(this.tenkan, this.kijun, this.spanA, this.spanB);
}

double? _midpointRange(List<double> highs, List<double> lows, int end, int period) {
  final start = end - period + 1;
  if (start < 0 || end >= highs.length || end >= lows.length) return null;
  final hi = highs.sublist(start, end + 1).reduce(math.max);
  final lo = lows.sublist(start, end + 1).reduce(math.min);
  return (hi + lo) / 2;
}

IchimokuData ichimokuSeries(List<double> highs, List<double> lows) {
  final n = math.min(highs.length, lows.length);
  final tenkan = List<double?>.filled(n, null);
  final kijun = List<double?>.filled(n, null);
  final rawA = List<double?>.filled(n, null);
  final rawB = List<double?>.filled(n, null);
  for (var i = 0; i < n; i++) {
    tenkan[i] = _midpointRange(highs, lows, i, 9);
    kijun[i] = _midpointRange(highs, lows, i, 26);
    final t = tenkan[i], k = kijun[i];
    if (t != null && k != null) rawA[i] = (t + k) / 2;
    rawB[i] = _midpointRange(highs, lows, i, 52);
  }
  final spanA = List<double?>.filled(n, null);
  final spanB = List<double?>.filled(n, null);
  for (var i = 26; i < n; i++) {
    spanA[i] = rawA[i - 26];
    spanB[i] = rawB[i - 26];
  }
  return IchimokuData(tenkan, kijun, spanA, spanB);
}

List<double> atrSeries(List<double> highs, List<double> lows, List<double> closes,
    [int period = 14]) {
  final n = [highs.length, lows.length, closes.length].reduce(math.min);
  if (n < period + 1) return [];
  final tr = <double>[];
  for (var i = 1; i < n; i++) {
    tr.add(math.max(highs[i] - lows[i],
        math.max((highs[i] - closes[i - 1]).abs(),
                 (lows[i] - closes[i - 1]).abs())));
  }
  final out = <double>[];
  var value = tr.take(period).reduce((a, b) => a + b) / period;
  out.add(value);
  for (var i = period; i < tr.length; i++) {
    value = (value * (period - 1) + tr[i]) / period;
    out.add(value);
  }
  return out;
}

// ---------- Independent buy / sell signal engine ----------

class SignalFactor {
  final String label;
  final double score;
  const SignalFactor(this.label, this.score);
}

class SignalScores {
  final double buyScore, sellScore, buyConfirmation, sellConfirmation;
  final List<SignalFactor> buyFactors, sellFactors;
  final double ema10, ema21, emaBuyScore, emaSellScore, emaTrailingStop;
  final bool emaCrossUp, emaCrossDown, emaTrailingExit;
  final double stochRsiK, stochRsiD, stochBuyScore, stochExitScore;
  final bool stochBuyCross, stochExitCross;
  final double tenkan, kijun, ichimokuBuyScore, ichimokuSellScore;
  final double cloudDistanceAtr;
  final bool ichimokuCrossUp, ichimokuCrossDown, cloudTwistUp, cloudTwistDown, overextendedFromCloud;
  final double bollingerBuyScore, bollingerSellScore;
  final bool bollingerReentryBuy, bollingerReentrySell;
  const SignalScores({
    required this.buyScore, required this.sellScore,
    required this.buyConfirmation, required this.sellConfirmation,
    required this.buyFactors, required this.sellFactors,
    required this.ema10, required this.ema21,
    required this.emaBuyScore, required this.emaSellScore,
    required this.emaTrailingStop, required this.emaTrailingExit,
    required this.emaCrossUp, required this.emaCrossDown,
    required this.stochRsiK, required this.stochRsiD,
    required this.stochBuyScore, required this.stochExitScore,
    required this.stochBuyCross, required this.stochExitCross,
    required this.tenkan, required this.kijun,
    required this.ichimokuBuyScore, required this.ichimokuSellScore,
    required this.cloudDistanceAtr, required this.ichimokuCrossUp,
    required this.ichimokuCrossDown, required this.cloudTwistUp,
    required this.cloudTwistDown, required this.overextendedFromCloud,
    required this.bollingerBuyScore, required this.bollingerSellScore,
    required this.bollingerReentryBuy, required this.bollingerReentrySell,
  });
}

double _bounded(double value, double maximum) =>
    value.clamp(0.0, maximum).toDouble();

double _factorTotal(List<SignalFactor> factors) =>
    factors.fold<double>(0, (sum, factor) => sum + factor.score)
        .clamp(0.0, 100.0).toDouble();

SignalScores signalScores(List<double> prices, List<double> volumes, [List<double>? opens, List<double>? highs, List<double>? lows]) {
  if (prices.length < 200 || volumes.length < 30) {
    return const SignalScores(buyScore: 0, sellScore: 0,
      buyConfirmation: 0, sellConfirmation: 0,
      buyFactors: [], sellFactors: [],
      ema10: 0, ema21: 0, emaBuyScore: 0, emaSellScore: 0,
      emaTrailingStop: 0, emaTrailingExit: false,
      emaCrossUp: false, emaCrossDown: false,
      stochRsiK: 50, stochRsiD: 50, stochBuyScore: 0,
      stochExitScore: 0, stochBuyCross: false, stochExitCross: false,
      tenkan: 0, kijun: 0, ichimokuBuyScore: 0, ichimokuSellScore: 0,
      cloudDistanceAtr: 0, ichimokuCrossUp: false, ichimokuCrossDown: false,
      cloudTwistUp: false, cloudTwistDown: false, overextendedFromCloud: false,
      bollingerBuyScore: 0, bollingerSellScore: 0,
      bollingerReentryBuy: false, bollingerReentrySell: false);
  }
  final p = prices.last;
  final s20 = sma(prices, 20), s50 = sma(prices, 50), s200 = sma(prices, 200);
  final rr = rsi(prices, 14);
  final year = prices.length > 365 ? prices.sublist(prices.length - 365) : prices;
  final high = year.reduce(math.max);
  final dd = high == 0 ? 0.0 : p / high - 1;
  final macdNow = macd(prices);
  final macdPrev = macd(prices.sublist(0, prices.length - 1));
  final improving = macdNow.hist > macdPrev.hist;
  final weakening = macdNow.hist < macdPrev.hist;
  final vol = volumeTrend(volumes);
  final bb = bollingerPosition(prices, 20);
  final bands = bollingerBands(prices, 20, 2);
  final hasBands = prices.length >= 21 &&
      bands.upper[prices.length - 1] != null &&
      bands.lower[prices.length - 1] != null &&
      bands.upper[prices.length - 2] != null &&
      bands.lower[prices.length - 2] != null;
  final prevClose = prices.length > 1 ? prices[prices.length - 2] : p;
  final prevUpper = hasBands ? bands.upper[prices.length - 2]! : p;
  final prevLower = hasBands ? bands.lower[prices.length - 2]! : p;
  final currentUpper = hasBands ? bands.upper.last! : p;
  final currentLower = hasBands ? bands.lower.last! : p;
  final currentOpen = opens != null && opens.length == prices.length ? opens.last : p;
  final previousOutsideLower = hasBands && prevClose < prevLower;
  final previousOutsideUpper = hasBands && prevClose > prevUpper;
  final bollingerReentryBuy = previousOutsideLower && p > currentOpen &&
      p >= currentLower && p <= currentUpper;
  final bollingerReentrySell = previousOutsideUpper && p < currentOpen &&
      p <= currentUpper && p >= currentLower;
  final bollingerBuyScore = bollingerReentryBuy ? 25.0 : 0.0;
  final bollingerSellScore = bollingerReentrySell ? 25.0 : 0.0;

  final rsis = rsiSeries(prices, 14);
  final rsiUp = rsis.length > 1 && (rsis.last ?? 50) > (rsis[rsis.length - 2] ?? 50);
  final rsiDown = rsis.length > 1 && (rsis.last ?? 50) < (rsis[rsis.length - 2] ?? 50);
  final stoch = stochasticRsi(prices);
  final hasStoch = stoch.k.length >= 2 && stoch.d.length >= 2;
  final k = hasStoch ? stoch.k.last : 50.0;
  final d = hasStoch ? stoch.d.last : 50.0;
  final kUp = hasStoch && stoch.k.last > stoch.k[stoch.k.length - 2];
  final stochPrevK = hasStoch ? stoch.k[stoch.k.length - 2] : 50.0;
  final stochPrevD = hasStoch ? stoch.d[stoch.d.length - 2] : 50.0;
  // Require a genuine K/D crossover while both lines remain in the extreme zone.
  final stochBuyCross = hasStoch && stochPrevK <= stochPrevD &&
      k > d && stochPrevK < 20 && stochPrevD < 20 && k < 20 && d < 20;
  final stochExitCross = hasStoch && stochPrevK >= stochPrevD &&
      k < d && stochPrevK > 80 && stochPrevD > 80 && k > 80 && d > 80;
  final stochBuyScore = stochBuyCross ? 30.0 : 0.0;
  final stochExitScore = stochExitCross ? 30.0 : 0.0;
  // Ichimoku uses true candle highs/lows; close-only fallbacks keep the
  // public signalScores helper backward-compatible for older tests/callers.
  final hi = highs != null && highs.length == prices.length ? highs : prices;
  final lo = lows != null && lows.length == prices.length ? lows : prices;
  final ichi = ichimokuSeries(hi, lo);
  final hasIchi = ichi.tenkan.length >= 2 &&
      ichi.tenkan.last != null && ichi.kijun.last != null &&
      ichi.tenkan[ichi.tenkan.length - 2] != null &&
      ichi.kijun[ichi.kijun.length - 2] != null;
  final tenkan = hasIchi ? ichi.tenkan.last! : 0.0;
  final kijun = hasIchi ? ichi.kijun.last! : 0.0;
  final ichimokuCrossUp = hasIchi &&
      ichi.tenkan[ichi.tenkan.length - 2]! <= ichi.kijun[ichi.kijun.length - 2]! &&
      tenkan > kijun;
  final ichimokuCrossDown = hasIchi &&
      ichi.tenkan[ichi.tenkan.length - 2]! >= ichi.kijun[ichi.kijun.length - 2]! &&
      tenkan < kijun;
  final atrs = atrSeries(hi, lo, prices);
  final atr = atrs.isEmpty ? 0.0 : atrs.last;
  final cloudA = ichi.spanA.isEmpty ? null : ichi.spanA.last;
  final cloudB = ichi.spanB.isEmpty ? null : ichi.spanB.last;
  final prevCloudA = ichi.spanA.length < 2 ? null : ichi.spanA[ichi.spanA.length - 2];
  final prevCloudB = ichi.spanB.length < 2 ? null : ichi.spanB[ichi.spanB.length - 2];
  final cloudReady = cloudA != null && cloudB != null;
  final cloudTop = cloudReady ? math.max(cloudA, cloudB) : 0.0;
  final cloudBottom = cloudReady ? math.min(cloudA, cloudB) : 0.0;
  final cloudGap = !cloudReady ? 0.0 : p > cloudTop
      ? p - cloudTop : p < cloudBottom ? cloudBottom - p : 0.0;
  final cloudDistanceAtr = atr > 0 ? cloudGap / atr : 0.0;
  // Beyond 1.5 ATR from the nearest cloud edge is treated as extended.
  final overextendedFromCloud = cloudReady && atr > 0 && cloudDistanceAtr > 1.5;
  final cloudTwistUp = cloudReady && prevCloudA != null && prevCloudB != null &&
      prevCloudA <= prevCloudB && cloudA > cloudB;
  final cloudTwistDown = cloudReady && prevCloudA != null && prevCloudB != null &&
      prevCloudA >= prevCloudB && cloudA < cloudB;
  final ichimokuBuyScore = ichimokuCrossUp && !overextendedFromCloud ? 25.0 : 0.0;
  final ichimokuSellScore = ichimokuCrossDown && !overextendedFromCloud ? 25.0 : 0.0;
  final ema10Series = emaSeries(prices, 10);
  final ema21Series = emaSeries(prices, 21);
  final ema10 = ema10Series.last, ema21 = ema21Series.last;
  final emaBull = ema10 > ema21;
  final emaBear = ema21 > ema10;
  final emaCrossUp = ema10Series.length > 1 &&
      ema10Series[ema10Series.length - 2] <= ema21Series[ema21Series.length - 2] &&
      emaBull;
  final emaCrossDown = ema10Series.length > 1 &&
      ema10Series[ema10Series.length - 2] >= ema21Series[ema21Series.length - 2] &&
      emaBear;
  final emaSpreadPct = ema21 == 0 ? 0.0 : (ema10 / ema21 - 1) * 100;
  final emaBuyScore = _bounded(emaSpreadPct / .75 * 100, 100);
  final emaSellScore = _bounded(-emaSpreadPct / .75 * 100, 100);
  // Close-based 3.5% trailing exit from the highest close since the latest
  // bullish EMA cross. This is independent of the mean-reversion setup scores.
  var lastCrossUpIndex = -1;
  for (var i = 1; i < ema10Series.length; i++) {
    if (ema10Series[i - 1] <= ema21Series[i - 1] &&
        ema10Series[i] > ema21Series[i]) {
      lastCrossUpIndex = i;
    }
  }
  var emaTrailingStop = 0.0;
  var emaTrailingExit = false;
  final entryIndex = lastCrossUpIndex + 1;
  if (lastCrossUpIndex >= 0 && entryIndex < prices.length && emaBull) {
    var peakSinceEntry = prices.sublist(entryIndex).reduce(math.max);
    if (opens != null && opens.length > entryIndex) {
      peakSinceEntry = math.max(peakSinceEntry, opens[entryIndex]);
    }
    emaTrailingStop = peakSinceEntry * .965;
    emaTrailingExit = prices.last <= emaTrailingStop;
  }

  // Independent setup scores. Neither is calculated as 100 minus the other.
  final buy = <SignalFactor>[
    SignalFactor('Oversold RSI', _bounded((42 - rr) * 1.25, 25)),
    SignalFactor('Drawdown from 1Y high', _bounded((-dd - .15) * 45, 20)),
    SignalFactor('Lower Bollinger position', _bounded((.40 - bb) * 50, 15)),
    SignalFactor('Below 50D / 200D trend',
      _bounded((1 - p / s50) * 18 + (1 - p / s200) * 17, 15)),
    SignalFactor('MACD recovery', improving
      ? _bounded((macdNow.hist - macdPrev.hist) / (p * .01) * 8, 15) : 0),
    SignalFactor('Volume with improving momentum',
      improving && vol > 1 ? _bounded((vol - 1) * 10, 10) : 0),
  ];
  final sell = <SignalFactor>[
    SignalFactor('Overbought RSI', _bounded((rr - 58) * 1.2, 25)),
    SignalFactor('Near 1Y high', _bounded((dd + .30) * 75, 20)),
    SignalFactor('Upper Bollinger position', _bounded((bb - .60) * 50, 15)),
    SignalFactor('Above 50D / 200D trend',
      _bounded((p / s50 - 1) * 18 + (p / s200 - 1) * 17, 15)),
    SignalFactor('MACD deterioration', weakening
      ? _bounded((macdPrev.hist - macdNow.hist) / (p * .01) * 8, 15) : 0),
    SignalFactor('Volume with weakening momentum',
      weakening && vol > 1 ? _bounded((vol - 1) * 10, 10) : 0),
  ];

  // Confirmation is independent of setup strength and measures directional
  // follow-through from MACD, RSI, price vs SMA20, Stoch RSI and volume.
  double buyConfirm = 0, sellConfirm = 0;
  if (improving) buyConfirm += 30;
  if (weakening) sellConfirm += 30;
  if (rsiUp) buyConfirm += 25;
  if (rsiDown) sellConfirm += 25;
  if (p > s20) buyConfirm += 20;
  if (p < s20) sellConfirm += 20;
  if (hasStoch && k > d && kUp) {
    buyConfirm += 15;
  } else if (hasStoch && k < d && !kUp) {
    sellConfirm += 15;
  }
  if (vol > 1) {
    if (improving) buyConfirm += 10;
    if (weakening) sellConfirm += 10;
  }
  return SignalScores(
    buyScore: _factorTotal(buy), sellScore: _factorTotal(sell),
    buyConfirmation: buyConfirm.clamp(0, 100).toDouble(),
    sellConfirmation: sellConfirm.clamp(0, 100).toDouble(),
    buyFactors: buy, sellFactors: sell,
    ema10: ema10, ema21: ema21,
    emaBuyScore: emaBuyScore, emaSellScore: emaSellScore,
    emaTrailingStop: emaTrailingStop, emaTrailingExit: emaTrailingExit,
    emaCrossUp: emaCrossUp, emaCrossDown: emaCrossDown,
    stochRsiK: k, stochRsiD: d, stochBuyScore: stochBuyScore,
    stochExitScore: stochExitScore, stochBuyCross: stochBuyCross,
    stochExitCross: stochExitCross,
    tenkan: tenkan, kijun: kijun,
    ichimokuBuyScore: ichimokuBuyScore, ichimokuSellScore: ichimokuSellScore,
    cloudDistanceAtr: cloudDistanceAtr, ichimokuCrossUp: ichimokuCrossUp,
    ichimokuCrossDown: ichimokuCrossDown, cloudTwistUp: cloudTwistUp,
    cloudTwistDown: cloudTwistDown, overextendedFromCloud: overextendedFromCloud,
    bollingerBuyScore: bollingerBuyScore, bollingerSellScore: bollingerSellScore,
    bollingerReentryBuy: bollingerReentryBuy, bollingerReentrySell: bollingerReentrySell);
}

String setupLabel(double score) {
  if (score >= 70) return 'STRONG SETUP';
  if (score >= 45) return 'DEVELOPING SETUP';
  if (score >= 25) return 'EARLY WATCH';
  return 'NO CLEAR SETUP';
}

String confirmationLabel(double score) {
  if (score >= 70) return 'STRONG CONFIRMATION';
  if (score >= 45) return 'DEVELOPING';
  return 'NOT CONFIRMED';
}

String signalAction(double setup, double confirmation, bool isBuy) {
  if (setup >= 70 && confirmation >= 70) {
    return isBuy ? 'Setup and upward momentum confirmation are aligned.'
      : 'Top-risk setup and downward confirmation are aligned.';
  }
  if (setup >= 70) return 'Strong setup, but reversal confirmation is missing.';
  if (setup >= 45 && confirmation >= 45) return 'Developing setup. Wait for stronger evidence.';
  return 'No actionable signal. Keep monitoring.';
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

 
// ---------- Unified strategy decision layer ----------
// Strategy families are weighted once to reduce double-counting correlated
// oscillators. Scores are heuristic confluence indices, never probabilities.
class UnifiedSignal {
  final double buyScore, sellScore;
  final String action, explanation;
  const UnifiedSignal(this.buyScore, this.sellScore, this.action, this.explanation);
}

UnifiedSignal unifiedSignal(
  SignalScores s,
  List<DivergenceSignal> divergences,
  List<double?> cciValues,
  List<double> prices,
) {
  final rsi4Values = rsiSeries(prices, 4);
  final rsi4Now = rsi4Values.isNotEmpty ? rsi4Values.last : null;
  final rsi4Prev = rsi4Values.length > 1 ? rsi4Values[rsi4Values.length - 2] : null;
  final rsi4Buy = rsi4Now != null && rsi4Prev != null && rsi4Now <= 30 && rsi4Now > rsi4Prev;
  final rsi4Sell = rsi4Now != null && rsi4Prev != null && rsi4Now >= 70 && rsi4Now < rsi4Prev;
  final cciNow = cciValues.isNotEmpty ? cciValues.last : null;
  final cciPrev = cciValues.length > 1 ? cciValues[cciValues.length - 2] : null;
  final cciBuy = cciNow != null && cciPrev != null && cciNow <= -100 && cciNow > cciPrev;
  final cciSell = cciNow != null && cciPrev != null && cciNow >= 100 && cciNow < cciPrev;
  final bullishDivergences = divergences.where((d) => !d.bearish).toList();
  final bearishDivergences = divergences.where((d) => d.bearish).toList();
  double divergenceStrength(List<DivergenceSignal> items) {
    if (items.isEmpty) return 0;
    final regular = items.where((d) => d.code.startsWith('RD')).length;
    final hidden = items.length - regular;
    return (regular * 55.0 + hidden * 30.0).clamp(0.0, 100.0).toDouble();
  }
  final buy = (s.buyScore * .22 + s.buyConfirmation * .12 +
    s.emaBuyScore * .14 + (s.stochBuyScore / 30 * 100) * .09 +
    (s.ichimokuBuyScore / 25 * 100) * .09 +
    (s.bollingerBuyScore / 25 * 100) * .07 +
    (cciBuy ? 100.0 : 0.0) * .07 + (rsi4Buy ? 100.0 : 0.0) * .10 +
    divergenceStrength(bullishDivergences) * .10).clamp(0.0, 100.0).toDouble();
  final sell = (s.sellScore * .22 + s.sellConfirmation * .12 +
    s.emaSellScore * .14 + (s.stochExitScore / 30 * 100) * .09 +
    (s.ichimokuSellScore / 25 * 100) * .09 +
    (s.bollingerSellScore / 25 * 100) * .07 +
    (cciSell ? 100.0 : 0.0) * .07 + (rsi4Sell ? 100.0 : 0.0) * .10 +
    divergenceStrength(bearishDivergences) * .10).clamp(0.0, 100.0).toDouble();
  final gap = (buy - sell).abs();
  final action = math.max(buy, sell) < 40 ? 'NO SIGNAL'
      : math.max(buy, sell) < 60 ? 'WATCH'
      : gap < 12 ? 'CONFLICT — WAIT'
      : buy > sell ? 'BUY BIAS' : 'SELL / RISK BIAS';
  final reasons = <String>[
    if (cciBuy) 'CCI bullish recovery',
    if (cciSell) 'CCI bearish rollover',
    if (rsi4Buy) 'RSI(4) oversold recovery',
    if (rsi4Sell) 'RSI(4) overbought rollover',
    if (bullishDivergences.isNotEmpty) 'bullish divergence (${bullishDivergences.length})',
    if (bearishDivergences.isNotEmpty) 'bearish divergence (${bearishDivergences.length})',
    if (s.emaCrossUp) 'fresh EMA bullish cross',
    if (s.emaCrossDown) 'fresh EMA bearish cross',
    if (s.emaTrailingExit) 'EMA trailing exit',
    if (s.stochBuyCross) 'Stoch RSI oversold cross',
    if (s.stochExitCross) 'Stoch RSI overbought cross',
    if (s.ichimokuCrossUp) 'Ichimoku bullish cross',
    if (s.ichimokuCrossDown) 'Ichimoku bearish cross',
    if (s.bollingerReentryBuy) 'Bollinger lower-band re-entry',
    if (s.bollingerReentrySell) 'Bollinger upper-band re-entry',
  ];
  return UnifiedSignal(buy, sell, action,
      reasons.isEmpty ? 'No fresh secondary trigger; setup and trend scores remain active.' : reasons.join(' • '));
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
      return card(const Text('CCI (20)\nWaiting for daily data...'));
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

  Widget strategyResearchPanel() {
    final market = m!;
    // Market.prices/opens/highs/lows contain completed candles only.
    // The forming live candle remains on the live chart and is excluded here
    // so historical signals cannot accidentally use an unfinished close.
    final count = [
      market.opens.length, market.highs.length, market.lows.length,
      market.prices.length,
    ].reduce(math.min);
    final bars = <DailyBar>[
      for (int i = 0; i < count; i++)
        DailyBar(
          time: market.lastCandleCloseUtc.subtract(Duration(days: count - 1 - i)),
          open: market.opens[i], high: market.highs[i], low: market.lows[i],
          close: market.prices[i],
          volume: i < market.volumes.length ? market.volumes[i] : 0,
        ),
    ];
    final stats = compareStrategies(bars, feeBps: 10, slippageBps: 5);
    const names = <StrategyModel, String>{
      StrategyModel.buyHold: 'A • Buy & Hold',
      StrategyModel.emaTrend: 'B • EMA 50 / 200',
      StrategyModel.twelveWeekMomentum: 'C • 12-week momentum',
      StrategyModel.breakout55Exit20: 'D • 55d breakout / 20d exit',
      StrategyModel.trendAtrRisk: 'E • Trend + ATR risk',
      StrategyModel.adaptiveTrend: 'F • Adaptive trend + Stoch RSI',
    };
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('BTC STRATEGY LAB — SIX MODELS',
          style: TextStyle(letterSpacing: 1.2, fontSize: 12, fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      Text('Closed daily candles only • $count bars • 0.10% fee + 0.05% slippage per side',
          style: const TextStyle(color: Colors.white54, fontSize: 10)),
      const SizedBox(height: 10),
      if (stats.isEmpty)
        const Text('At least 250 completed daily candles are required.')
      else ...[
        for (final item in stats) ...[
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 5, child: Text(names[item.model]!,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
            Expanded(flex: 2, child: Text(
              '${item.totalReturn >= 0 ? '+' : ''}${item.totalReturn.toStringAsFixed(1)}%',
              textAlign: TextAlign.end,
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold,
                color: item.totalReturn >= 0 ? Colors.greenAccent : Colors.redAccent))),
            Expanded(flex: 2, child: Text('${item.maxDrawdown.toStringAsFixed(1)}%',
              textAlign: TextAlign.end,
              style: const TextStyle(fontSize: 11, color: Colors.orangeAccent))),
          ]),
          Padding(padding: const EdgeInsets.only(top: 3, bottom: 7),
            child: Text(
              'Trades: ${item.trades} • Win: ${item.winRate.toStringAsFixed(0)}% • PF: ${item.profitFactor.isInfinite ? '∞' : item.profitFactor.toStringAsFixed(2)} • Exposure: ${item.exposure.toStringAsFixed(0)}%',
              style: const TextStyle(color: Colors.white54, fontSize: 9))),
          const Divider(height: 1, color: Colors.white12),
        ],
      ],
      const SizedBox(height: 8),
      const Text(
        'Exploratory comparison on the app’s currently loaded history. Signals use completed candles and execute at the next open. Fees and slippage are modeled; this is not yet a multi-cycle out-of-sample validation.',
        style: TextStyle(color: Colors.white54, fontSize: 10, height: 1.4)),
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

  Widget signalCard(String title, double score, double confirmation, bool isBuy) {
    final color = isBuy ? Colors.greenAccent : Colors.redAccent;
    return card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(title, style: const TextStyle(letterSpacing: 1.2, fontSize: 12)),
        Text('${score.toStringAsFixed(0)}/100',
          style: TextStyle(fontSize: 27, fontWeight: FontWeight.w900, color: color)),
      ]),
      const SizedBox(height: 10),
      LinearProgressIndicator(value: (score / 100).clamp(0.0, 1.0).toDouble(), minHeight: 10,
        valueColor: AlwaysStoppedAnimation<Color>(color)),
      const SizedBox(height: 10),
      Text(setupLabel(score), style: TextStyle(fontWeight: FontWeight.w900, color: color)),
      const SizedBox(height: 6),
      Text('Confirmation: ${confirmation.toStringAsFixed(0)}/100 — ${confirmationLabel(confirmation)}',
        style: const TextStyle(color: Colors.white70, fontSize: 12)),
      const SizedBox(height: 6),
      Text(signalAction(score, confirmation, isBuy),
        style: const TextStyle(color: Colors.white70)),
    ]));
  }

  Widget factorScoreRow(SignalFactor factor) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      Expanded(child: Text(factor.label, style: const TextStyle(color: Colors.white70))),
      Text(factor.score.toStringAsFixed(1),
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
    ]),
  );

  @override
  Widget build(BuildContext context) {
    final signals = m == null ? null
      : signalScores(m!.analysisPrices, m!.analysisVolumes, m!.analysisOpens, m!.analysisHighs, m!.analysisLows);
    final divergences = m == null ? <DivergenceSignal>[] : dailyDivergences(m!);
    final unified = signals == null || m == null ? null
        : unifiedSignal(signals, divergences, cciAligned(m!), m!.analysisPrices);
    return Scaffold(
      appBar: AppBar(
          title: const Text('BTC Radar 6.1 by Ali Saghafi', style: TextStyle(fontWeight: FontWeight.w900)),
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
              if (unified != null) ...[
                card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('UNIFIED STRATEGY SIGNAL', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                  const SizedBox(height: 8),
                  Text(unified.action, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900,
                    color: unified.action.startsWith('BUY') ? Colors.greenAccent :
                      unified.action.startsWith('SELL') ? Colors.redAccent : Colors.orangeAccent)),
                  const SizedBox(height: 10),
                  Text('BUY confluence: ${unified.buyScore.toStringAsFixed(0)}/100',
                    style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
                  Text('SELL / risk confluence: ${unified.sellScore.toStringAsFixed(0)}/100',
                    style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  Text(unified.explanation, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  const SizedBox(height: 6),
                  const Text('Weighted confluence index, not a probability. Live-candle values are provisional until daily close.',
                    style: TextStyle(color: Colors.white38, fontSize: 10)),
                ])),
                const SizedBox(height: 12),
              ],
              if (signals != null && signals.buyFactors.isNotEmpty) ...[
                signalCard('BUY SETUP', signals.buyScore, signals.buyConfirmation, true),
                const SizedBox(height: 12),
                signalCard('SELL / TOP-RISK SETUP', signals.sellScore, signals.sellConfirmation, false),
                const SizedBox(height: 12),
                card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('MARKET CONFIRMATION', style: TextStyle(letterSpacing: 1.3, fontSize: 12)),
                  const SizedBox(height: 8),
                  Text('Buy confirmation: ${signals.buyConfirmation.toStringAsFixed(0)}/100'),
                  Text('Sell confirmation: ${signals.sellConfirmation.toStringAsFixed(0)}/100'),
                  const SizedBox(height: 6),
                  const Text('Setup strength and confirmation are separate. A strong setup without confirmation is a watch, not an entry signal.',
                    style: TextStyle(color: Colors.white54, fontSize: 11)),
                ])),
              ] else
                card(const Text('Insufficient history for reliable buy/sell scoring.')),
              const SizedBox(height: 12),
              if (signals != null) card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('TECHNICAL FACTORS', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                const SizedBox(height: 10),
                Text('Bollinger re-entry BUY / SELL score: ${signals.bollingerBuyScore.toStringAsFixed(0)} / ${signals.bollingerSellScore.toStringAsFixed(0)} /25'),
                if (signals.bollingerReentryBuy) const Text('BOLLINGER LOWER-BAND RE-ENTRY — BUY', style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
                if (signals.bollingerReentrySell) const Text('BOLLINGER UPPER-BAND RE-ENTRY — SELL', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                Text('Ichimoku Tenkan / Kijun: ${usd(signals.tenkan)} / ${usd(signals.kijun)}'),
                Text('Ichimoku BUY / SELL cross score: ${signals.ichimokuBuyScore.toStringAsFixed(0)} / ${signals.ichimokuSellScore.toStringAsFixed(0)} /25'),
                if (signals.ichimokuCrossUp && !signals.overextendedFromCloud) const Text('ICHIMOKU TENKAN CROSSED ABOVE KIJUN — BUY', style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
                if (signals.ichimokuCrossDown && !signals.overextendedFromCloud) const Text('ICHIMOKU TENKAN CROSSED BELOW KIJUN — SELL', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                Text('Price distance from cloud: ${signals.cloudDistanceAtr.toStringAsFixed(2)} ATR'),
                if (signals.overextendedFromCloud) const Text('PRICE EXTENDED FROM KUMO — AVOID CHASING', style: TextStyle(color: Colors.orangeAccent, fontWeight: FontWeight.bold)),
                if (signals.cloudTwistUp) const Text('KUMO TWIST UP — SHARP-MOVE WATCH', style: TextStyle(color: Colors.greenAccent)),
                if (signals.cloudTwistDown) const Text('KUMO TWIST DOWN — SHARP-MOVE WATCH', style: TextStyle(color: Colors.redAccent)),
                Text('EMA 10: ${usd(emaSeries(m!.analysisPrices, 10).last)}'),
                Text('EMA 21: ${usd(emaSeries(m!.analysisPrices, 21).last)}'),
                Text('Stoch RSI K / D: ${signals.stochRsiK.toStringAsFixed(1)} / ${signals.stochRsiD.toStringAsFixed(1)}'),
                Text('Stoch RSI BUY score: ${signals.stochBuyScore.toStringAsFixed(0)}/30'),
                Text('Stoch RSI EXIT score: ${signals.stochExitScore.toStringAsFixed(0)}/30'),
                if (signals.stochBuyCross) const Text('STOCH RSI BUY CROSS — below 20', style: TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold)),
                if (signals.stochExitCross) const Text('STOCH RSI EXIT CROSS — above 80', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                Text('EMA 10/21: ${signals.ema10 > signals.ema21 ? 'BULLISH (10 ABOVE 21)' : 'BEARISH (21 ABOVE 10)'}'),
                Text('EMA BUY TREND SCORE: ${signals.emaBuyScore.toStringAsFixed(0)}/100'),
                Text('EMA SELL TREND SCORE: ${signals.emaSellScore.toStringAsFixed(0)}/100'),
                if (signals.emaCrossUp) const Text('FRESH EMA CROSS UP: BUY SIGNAL', style: TextStyle(color: Colors.greenAccent)),
                if (signals.emaCrossDown) const Text('FRESH EMA CROSS DOWN: SELL SIGNAL', style: TextStyle(color: Colors.redAccent)),
                if (signals.emaTrailingStop > 0) Text('EMA 3.5% trailing exit level: ${usd(signals.emaTrailingStop)}'),
                if (signals.emaTrailingExit) const Text('EMA TRAILING EXIT TRIGGERED', style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                Text('50D SMA: ${usd(sma(m!.analysisPrices, 50))}'),
                Text('200D SMA: ${usd(sma(m!.analysisPrices, 200))}'),
                Text('RSI(14): ${rsi(m!.analysisPrices, 14).toStringAsFixed(1)}'),
                Text('MACD histogram: ${macd(m!.analysisPrices).hist.toStringAsFixed(2)}'),
                Text('Volume trend (7d/30d): ${volumeTrend(m!.analysisVolumes).toStringAsFixed(2)}x'),
                Text('Bollinger position: ${(bollingerPosition(m!.analysisPrices, 20) * 100).toStringAsFixed(0)}%'),
              ])),
              if (signals != null && signals.buyFactors.isNotEmpty) ...[
                const SizedBox(height: 12),
                card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('BUY SCORE BREAKDOWN', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                  const SizedBox(height: 8),
                  for (final factor in signals.buyFactors) factorScoreRow(factor),
                ])),
                const SizedBox(height: 12),
                card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('SELL SCORE BREAKDOWN', style: TextStyle(letterSpacing: 1.5, fontSize: 12)),
                  const SizedBox(height: 8),
                  for (final factor in signals.sellFactors) factorScoreRow(factor),
                ])),
              ],
              const SizedBox(height: 12),
              chart(m!),
              const SizedBox(height: 12),
              elliottDailyPanel(),
              const SizedBox(height: 12),
              divergencePanel(),
              const SizedBox(height: 12),
              strategyResearchPanel(),
              const SizedBox(height: 12),
              rsiPanel(),
              const SizedBox(height: 12),
              stochPanel(),
              const SizedBox(height: 12),
              cciPanel(),
              const SizedBox(height: 12),
              card(const Text(
                  'SIGNAL RULES\n\n'
                  'BUY SETUP: independent score from 0 to 100; higher means stronger potential bottom / rebound conditions.\n'
                  'SELL SETUP: independent score from 0 to 100; higher means stronger potential top / downside-risk conditions.\n'
                  'CONFIRMATION: separate 0 to 100 score measuring whether price and momentum support that direction.\n'
                  'EMA TREND STRATEGY: EMA 10 above EMA 21 gives a separate BUY trend score; EMA 21 above EMA 10 gives a separate SELL trend score. Fresh crosses are independent trend signals. A close-based 3.5% trailing exit is measured from the highest close since the latest bullish cross.\n'
                  'ICHIMOKU: Tenkan/Kijun fresh cross scores 25 points only when price is not extended beyond 1.5 ATR from the current visible Kumo. Cloud twists are forward-cloud momentum warnings, not standalone buy/sell signals. All Ichimoku calculations include the current live candle.\n\n'
                  'UNIFIED SIGNAL: weighted confluence from independent BUY/SELL setup, confirmation, EMA trend, Stoch RSI cross, Ichimoku cross, Bollinger re-entry, CCI reversal and RSI(4)/CCI/Stoch RSI divergence families. Correlated oscillators are grouped by strategy family to limit double-counting. Elliott source count remains contextual only until BTC Radar has its own validated multi-timeframe wave engine. A setup score is not a probability or entry instruction. Live-candle signals are provisional until daily close. On-chain and ETF flow factors are not included.',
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

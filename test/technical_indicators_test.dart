import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:btc_radar/main.dart';

void main() {
  group('Wilder RSI', () {
    test('flat prices return neutral RSI after warm-up', () {
      final values = rsiSeries(List<double>.filled(30, 100), 14);
      expect(values[13], isNull);
      expect(values[14], 50);
      expect(values.last, 50);
    });
    test('monotonic gains and losses reach their expected limits', () {
      final rising = List<double>.generate(40, (i) => 100 + i.toDouble());
      final falling = List<double>.generate(40, (i) => 200 - i.toDouble());
      expect(rsi(rising, 14), 100);
      expect(rsi(falling, 14), 0);
    });
  });

  group('technical indicators', () {
    test('CCI is neutral for a constant typical-price series', () {
      final values = cciSeries(List<double>.filled(25, 50000));
      expect(values, isNotEmpty);
      expect(values.every((v) => v == 0), isTrue);
    });
    test('Bollinger bands use 20-period population standard deviation', () {
      final closes = List<double>.filled(25, 100);
      final bands = bollingerBands(closes);
      expect(bands.middle[18], isNull);
      expect(bands.middle[19], 100);
      expect(bands.upper[19], 100);
      expect(bands.lower[19], 100);
      expect(bands.upper.last, 100);
    });
    test('Ichimoku uses 9/26/52 ranges and shifts cloud 26 candles forward', () {
      final highs = List<double>.generate(100, (i) => 100 + i.toDouble());
      final lows = List<double>.generate(100, (i) => 90 + i.toDouble());
      final result = ichimokuSeries(highs, lows);
      expect(result.tenkan[7], isNull);
      expect(result.tenkan[8], closeTo(99, 1e-9));
      expect(result.kijun[25], closeTo(107.5, 1e-9));
      expect(result.spanA[50], isNull);
      expect(result.spanA[51], isNotNull);
      expect(result.spanB[77], isNotNull);
      expect(result.spanB[76], isNull);
    });
    test('ATR returns a positive volatility scale for rising candles', () {
      final closes = List<double>.generate(80, (i) => 100 + i.toDouble());
      final highs = closes.map((v) => v + 2).toList();
      final lows = closes.map((v) => v - 2).toList();
      final values = atrSeries(highs, lows, closes);
      expect(values, isNotEmpty);
      expect(values.last, greaterThan(0));
    });
    test('Stoch RSI values remain inside the 0–100 range', () {
      final prices = List<double>.generate(180,
        (i) => 50000 + i * 12 + 700 * (i % 9) / 9);
      final result = stochasticRsi(prices);
      expect(result.k, isNotEmpty);
      expect(result.d, isNotEmpty);
      expect(result.k.every((v) => v >= 0 && v <= 100), isTrue);
      expect(result.d.every((v) => v >= 0 && v <= 100), isTrue);
    });
  });

  group('unified strategy signal', () {
    test('combines strategy families and returns bounded confluence scores', () {
      final prices = List<double>.generate(400, (i) => 70000 - i * 100.0);
      final scores = signalScores(prices, List<double>.filled(400, 1000));
      final result = unifiedSignal(scores, [
        DivergenceSignal('RSI (4)', 'RD+', 'Regular bullish divergence', 350, 370, false),
        DivergenceSignal('CCI (20)', 'HD+', 'Hidden bullish divergence', 351, 371, false),
      ], [...List<double?>.filled(399, -130), -120], prices);
      expect(result.buyScore, inInclusiveRange(0, 100));
      expect(result.sellScore, inInclusiveRange(0, 100));
      expect(result.action, isNotEmpty);
    });

    test('missing CCI and divergences add no fabricated contribution', () {
      final prices = List<double>.generate(400, (i) => 50000 + i * 2.0);
      final scores = signalScores(prices, List<double>.filled(400, 1000));
      final baseline = unifiedSignal(scores, [], List<double?>.filled(400, 0), prices);
      final noCci = unifiedSignal(scores, [], [], prices);
      expect(baseline.buyScore, closeTo(noCci.buyScore, 1e-9));
      expect(baseline.sellScore, closeTo(noCci.sellScore, 1e-9));
    });
  });

  group('independent buy and sell signal engine', () {
    test('insufficient history produces no fabricated signals', () {
      final result = signalScores(List<double>.filled(100, 50000),
        List<double>.filled(100, 1000));
      expect(result.buyScore, 0);
      expect(result.sellScore, 0);
      expect(result.buyConfirmation, 0);
      expect(result.sellConfirmation, 0);
      expect(result.buyFactors, isEmpty);
    });
    test('strong sustained rise favours sell-risk setup over buy setup', () {
      final prices = List<double>.generate(400, (i) => 20000 + i * 100.0);
      final result = signalScores(prices, List<double>.filled(400, 1000));
      expect(result.sellScore, greaterThan(result.buyScore));
      expect(result.sellFactors, hasLength(6));
      expect(result.buyFactors, hasLength(6));
    });
    test('deep decline can build buy setup without making scores complements', () {
      final prices = List<double>.generate(400, (i) =>
        i < 250 ? 60000 - i * 60.0 : 45000 - (i - 250) * 35.0);
      final result = signalScores(prices, List<double>.filled(400, 1000));
      expect(result.buyScore, greaterThan(result.sellScore));
      expect(result.buyScore + result.sellScore, isNot(100));
    });
    test('EMA 10 above EMA 21 adds bullish score; EMA 21 above EMA 10 adds bearish score', () {
      final rising = List<double>.generate(400, (i) => 20000 + i * 100.0);
      final falling = List<double>.generate(400, (i) => 70000 - i * 100.0);
      final buy = signalScores(rising, List<double>.filled(400, 1000));
      final sell = signalScores(falling, List<double>.filled(400, 1000));
      expect(buy.ema10, greaterThan(buy.ema21));
      expect(buy.emaBuyScore, greaterThan(0));
      expect(buy.emaSellScore, 0);
      expect(sell.ema21, greaterThan(sell.ema10));
      expect(sell.emaSellScore, greaterThan(0));
      expect(sell.emaBuyScore, 0);
    });
    test('EMA trailing exit activates after a 3.5% fall from the post-cross peak', () {
      final prices = <double>[
        ...List<double>.generate(300, (i) => 60000 - i * 100.0),
        ...List<double>.generate(60, (i) => 30000 + i * 150.0),
        ...List<double>.generate(5, (i) => 39000 - i * 500.0),
      ];
      final result = signalScores(prices, List<double>.filled(prices.length, 1000));
      expect(result.emaTrailingStop, greaterThan(0));
      expect(result.emaTrailingExit, isTrue);
    });
    test('Stoch RSI extreme crossover scores are independently exposed', () {
      final prices = List<double>.generate(500,
        (i) => 50000 + 9000 * math.sin(i / 11) + i * 4.0);
      final result = signalScores(prices, List<double>.filled(500, 1000));
      expect(result.stochRsiK, inInclusiveRange(0, 100));
      expect(result.stochRsiD, inInclusiveRange(0, 100));
      expect(result.stochBuyScore, anyOf(0, 30));
      expect(result.stochExitScore, anyOf(0, 30));
    });
    test('scores and confirmations stay bounded', () {
      final prices = List<double>.generate(500,
        (i) => 50000 + 9000 * math.sin(i / 11) + i * 4.0);
      final result = signalScores(prices, List<double>.filled(500, 1000));
      for (final value in [
        result.buyScore, result.sellScore, result.buyConfirmation,
        result.sellConfirmation,
        ...result.buyFactors.map((f) => f.score),
        ...result.sellFactors.map((f) => f.score),
      ]) {
        expect(value, inInclusiveRange(0, 100));
      }
    });
  });
}

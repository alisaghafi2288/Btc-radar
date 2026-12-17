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

    test('Stoch RSI values remain inside the 0–100 range', () {
      final prices = List<double>.generate(
        180,
        (i) => 50000 + i * 12 + 700 * (i % 9) / 9,
      );
      final result = stochasticRsi(prices);
      expect(result.k, isNotEmpty);
      expect(result.d, isNotEmpty);
      expect(result.k.every((v) => v >= 0 && v <= 100), isTrue);
      expect(result.d.every((v) => v >= 0 && v <= 100), isTrue);
    });
  });

  group('radar score direction', () {
    test('rising market scores more top-risk than falling market', () {
      final rising = List<double>.generate(260, (i) => 20000 + i * 100.0);
      final falling = List<double>.generate(260, (i) => 46000 - i * 100.0);
      final risingScore = radarScore(rising, List<double>.filled(260, 1000)).score;
      final fallingScore = radarScore(falling, List<double>.filled(260, 1000)).score;
      expect(risingScore, greaterThan(fallingScore));
    });

    test('insufficient history returns neutral rather than a false signal', () {
      final result = radarScore(List<double>.filled(100, 50000), List<double>.filled(100, 1));
      expect(result.score, 50);
    });
  });
}

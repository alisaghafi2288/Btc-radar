import 'package:flutter_test/flutter_test.dart';
import 'package:btc_radar/adaptive_trend_engine.dart';

void main() {
  test('compares all six models when enough daily history is available', () {
    final bars = List<DailyBar>.generate(600, (i) {
      final trend = 22000 + i * 18.0;
      final cycle = 1200 * (i % 31) / 31;
      final close = trend + cycle;
      return DailyBar(
        time: DateTime.utc(2021).add(Duration(days: i)),
        open: close - 25, high: close + 140, low: close - 140,
        close: close, volume: 1000 + i.toDouble(),
      );
    });
    final result = compareStrategies(bars);
    expect(result.length, 6);
    expect(result.map((row) => row.model).toSet().length, 6);
    for (final row in result) {
      expect(row.totalReturn.isFinite, isTrue);
      expect(row.maxDrawdown.isFinite, isTrue);
      expect(row.trades, greaterThanOrEqualTo(0));
    }
  });

  test('rejects insufficient warm-up history', () {
    final bars = List<DailyBar>.generate(100, (i) => DailyBar(
      time: DateTime.utc(2025).add(Duration(days: i)),
      open: 100, high: 102, low: 98, close: 100,
    ));
    expect(compareStrategies(bars), isEmpty);
  });

  test('applies fee and slippage to round-trip returns', () {
    final bars = List<DailyBar>.generate(300, (i) {
      final close = 100.0 + i;
      return DailyBar(time: DateTime.utc(2024).add(Duration(days: i)),
        open: close, high: close + 2, low: close - 2, close: close);
    });
    final noCost = compareStrategies(bars, feeBps: 0, slippageBps: 0);
    final withCost = compareStrategies(bars, feeBps: 10, slippageBps: 5);
    expect(withCost.first.totalReturn, lessThan(noCost.first.totalReturn));
  });
}

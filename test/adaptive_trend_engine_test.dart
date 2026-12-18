import 'package:flutter_test/flutter_test.dart';
import 'package:btc_radar/adaptive_trend_engine.dart';

void main() {
  test('returns six model rows once sufficient daily history is supplied', () {
    final bars = List<DailyBar>.generate(500, (i) {
      final close = 20000 + i * 30 + 900 * (i % 17) / 17;
      return DailyBar(time: DateTime.utc(2024).add(Duration(days: i)),
        open: close - 20, high: close + 120, low: close - 120,
        close: close, volume: 1000 + i.toDouble());
    });
    final result = compareStrategies(bars);
    expect(result.length, 6);
    expect(result.map((x) => x.model).toSet().length, 6);
  });

  test('insufficient history is rejected instead of fabricating metrics', () {
    expect(compareStrategies(const []), isEmpty);
  });
}

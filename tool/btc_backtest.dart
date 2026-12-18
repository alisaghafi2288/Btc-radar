import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../lib/adaptive_trend_engine.dart';

Future<void> main() async {
  final uri=Uri.https('api.binance.com','/api/v3/klines',{
    'symbol':'BTCUSDT','interval':'1d','limit':'730',
  });
  final response=await http.get(uri,headers:{'Accept':'application/json'})
      .timeout(const Duration(seconds:30));
  if(response.statusCode!=200) {
    throw HttpException('Binance HTTP ${response.statusCode}: ${response.body}');
  }
  final now=DateTime.now().toUtc();
  final raw=jsonDecode(response.body) as List<dynamic>;
  final bars=<DailyBar>[];
  for(final row in raw) {
    final x=row as List<dynamic>;
    final closeTime=DateTime.fromMillisecondsSinceEpoch((x[6] as num).toInt(),isUtc:true);
    if(!closeTime.isBefore(now)) continue; // Never backtest the forming candle.
    double n(int i)=>(x[i] as num).toDouble();
    bars.add(DailyBar(
      time:DateTime.fromMillisecondsSinceEpoch((x[0] as num).toInt(),isUtc:true),
      open:n(1),high:n(2),low:n(3),close:n(4),volume:n(5),
    ));
  }
  if(bars.length<250) throw StateError('Only ${bars.length} completed daily bars returned.');
  final stats=compareStrategies(bars,feeBps:10,slippageBps:5);
  final names={
    StrategyModel.buyHold:'A Buy & Hold',
    StrategyModel.emaTrend:'B EMA 50/200',
    StrategyModel.twelveWeekMomentum:'C 12-week momentum',
    StrategyModel.breakout55Exit20:'D 55d breakout / 20d exit',
    StrategyModel.trendAtrRisk:'E Trend + ATR risk',
    StrategyModel.adaptiveTrend:'F Adaptive trend + Stoch RSI',
  };
  final result={
    'symbol':'BTCUSDT','interval':'1d','source':'Binance public klines',
    'generatedAtUtc':now.toIso8601String(),
    'firstBarUtc':bars.first.time.toIso8601String(),
    'lastCompletedBarUtc':bars.last.time.toIso8601String(),
    'bars':bars.length,'feeBpsPerSide':10,'slippageBpsPerSide':5,
    'execution':'signal on completed close; fill at next open; long-only; no leverage',
    'strategies':stats.map((s)=>{
      'model':names[s.model],'trades':s.trades,'wins':s.wins,
      'winRatePct':double.parse(s.winRate.toStringAsFixed(2)),
      'totalReturnPct':double.parse(s.totalReturn.toStringAsFixed(2)),
      'maxDrawdownPct':double.parse(s.maxDrawdown.toStringAsFixed(2)),
      'profitFactor':s.profitFactor.isFinite?double.parse(s.profitFactor.toStringAsFixed(3)):'Infinity',
      'exposurePct':double.parse(s.exposure.toStringAsFixed(2)),
    }).toList(),
  };
  final encoded=const JsonEncoder.withIndent('  ').convert(result);
  stdout.writeln(encoded);
  await Directory('build').create(recursive:true);
  await File('build/btc_strategy_backtest.json').writeAsString(encoded);
}

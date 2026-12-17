import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
class _WavePivot { final int index; final double price; final bool high; const _WavePivot(this.index,this.price,this.high); }
class _WaveCount { final List<_WavePivot> pivots; final List<String> labels; final String direction,status; final double invalidation; const _WaveCount(this.pivots,this.labels,this.direction,this.status,this.invalidation); }
class ElliottWavePanel extends StatelessWidget {
 final List<double> opens,highs,lows,closes;
 const ElliottWavePanel({super.key,required this.opens,required this.highs,required this.lows,required this.closes});
 List<_WavePivot> _pivots(){
  if(closes.length<20)return [];
  const reversal=.04,minBars=5; final out=<_WavePivot>[]; int ei=0; double ex=closes.first; bool high=true,init=false;
  for(int i=1;i<closes.length;i++){
   if(!init){if(closes[i]>ex){ex=closes[i];ei=i;} if(closes[i]<=ex*(1-reversal)&&i-ei>=minBars){out.add(_WavePivot(ei,ex,true));high=false;init=true;ex=closes[i];ei=i;}}
   else if(high){if(closes[i]>ex){ex=closes[i];ei=i;} if(closes[i]<=ex*(1-reversal)&&i-ei>=minBars){out.add(_WavePivot(ei,ex,true));high=false;ex=closes[i];ei=i;}}
   else{if(closes[i]<ex){ex=closes[i];ei=i;} if(closes[i]>=ex*(1+reversal)&&i-ei>=minBars){out.add(_WavePivot(ei,ex,false));high=true;ex=closes[i];ei=i;}}
  } return out;
 }
 _WaveCount _count(List<_WavePivot> all){
  final p=all.length>6?all.sublist(all.length-6):all;
  if(p.length<6)return _WaveCount(p,[],'—','Waiting for six confirmed daily pivots (4% reversal; minimum 5 bars).',double.nan);
  final up=!p[0].high&&p[1].high&&!p[2].high&&p[3].high&&!p[4].high&&p[5].high;
  final dn=p[0].high&&!p[1].high&&p[2].high&&!p[3].high&&p[4].high&&!p[5].high;
  bool ok=false; String dir='—'; double inv=double.nan;
  if(up){final a=p[1].price-p[0].price,b=p[3].price-p[2].price,c=p[5].price-p[4].price;
   ok=p[2].price>p[0].price&&p[3].price>p[1].price&&p[4].price>p[1].price&&p[5].price>p[3].price&&b>=math.min(a,c);dir='BULLISH';inv=p[0].price;}
  else if(dn){final a=p[0].price-p[1].price,b=p[2].price-p[3].price,c=p[4].price-p[5].price;
   ok=p[2].price<p[0].price&&p[3].price<p[1].price&&p[4].price<p[1].price&&p[5].price<p[3].price&&b>=math.min(a,c);dir='BEARISH';inv=p[0].price;}
  if(!ok)return _WaveCount(p,[],'—','No rule-valid five-wave impulse in the latest six confirmed pivots. No forced labels.',double.nan);
  return _WaveCount(p,['0','1','2','3','4','5'],dir,'Provisional impulse candidate: basic wave-2, wave-3, wave-4 and wave-5 checks pass.',inv);
 }
 @override Widget build(BuildContext context){
  final start=math.max(0,closes.length-180).toInt(); final piv=_pivots().where((p)=>p.index>=start).toList(); final c=_count(piv);
  final bars=<CandlestickSpot>[for(int i=start;i<closes.length;i++)CandlestickSpot(x:(i-start).toDouble(),open:opens[i],high:highs[i],low:lows[i],close:closes[i])];
  if(bars.isEmpty)return const SizedBox.shrink(); final lo=bars.map((e)=>e.low).reduce(math.min),hi=bars.map((e)=>e.high).reduce(math.max);final span=math.max(1.0,hi-lo).toDouble();
  return Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
   const Text('ELLIOTT WAVE — BTC / USD • DAILY',style:TextStyle(fontSize:12,letterSpacing:1.1,fontWeight:FontWeight.bold)),
   const SizedBox(height:6),Text(c.direction=='—'?'COUNT: NOT CONFIRMED':'PRIMARY CANDIDATE: ${c.direction}',style:TextStyle(fontWeight:FontWeight.w900,color:c.direction=='BULLISH'?Colors.greenAccent:c.direction=='BEARISH'?Colors.redAccent:Colors.white70)),
   const SizedBox(height:4),Text(c.status,style:const TextStyle(color:Colors.white70,fontSize:11)),const SizedBox(height:12),
   SizedBox(height:245,child:Stack(children:[
    Positioned.fill(child:CandlestickChart(CandlestickChartData(candlestickSpots:bars,minX:0,maxX:math.max(1,bars.length-1).toDouble(),minY:lo-span*.07,maxY:hi+span*.07,gridData:const FlGridData(show:false),titlesData:const FlTitlesData(show:false),borderData:FlBorderData(show:false),candlestickTouchData:CandlestickTouchData(enabled:true,touchTooltipData:CandlestickTouchTooltipData(fitInsideHorizontally:true,fitInsideVertically:true))))),
    Positioned.fill(child:IgnorePointer(child:CustomPaint(painter:_WaveLabelPainter(pivots:c.pivots,labels:c.labels,startIndex:start,minPrice:lo-span*.07,maxPrice:hi+span*.07,maxIndex:math.max(1,bars.length-1).toDouble())))),
   ])),
   const SizedBox(height:8),if(c.invalidation.isFinite)Text('Impulse invalidation: \${c.invalidation.toStringAsFixed(0)}',style:const TextStyle(color:Colors.orangeAccent,fontWeight:FontWeight.bold)),
   const Text('Confirmed ZigZag pivots • 4% reversal • minimum 5 bars • last 180 daily candles',style:const TextStyle(color:Colors.white54,fontSize:10)),
   const SizedBox(height:4),const Text('Automated structural candidate, not a live analyst publication or guaranteed forecast. Elliott counts are subjective; verify before trading.',style:TextStyle(color:Colors.white38,fontSize:10)),
  ])));
 }
}
class _WaveLabelPainter extends CustomPainter{
 final List<_WavePivot> pivots;final List<String> labels;final int startIndex;final double minPrice,maxPrice,maxIndex;
 _WaveLabelPainter({required this.pivots,required this.labels,required this.startIndex,required this.minPrice,required this.maxPrice,required this.maxIndex});
 @override void paint(Canvas canvas,Size size){
  final paint=Paint()..color=const Color(0xfff2a900)..strokeWidth=1.5;
  for(int i=1;i<pivots.length;i++){final a=pivots[i-1],b=pivots[i];final ax=(a.index-startIndex)/maxIndex*size.width,bx=(b.index-startIndex)/maxIndex*size.width;final ay=size.height-(a.price-minPrice)/(maxPrice-minPrice)*size.height,by=size.height-(b.price-minPrice)/(maxPrice-minPrice)*size.height;canvas.drawLine(Offset(ax,ay),Offset(bx,by),paint);}
  for(int i=0;i<pivots.length;i++){final p=pivots[i];final x=(p.index-startIndex)/maxIndex*size.width,y=size.height-(p.price-minPrice)/(maxPrice-minPrice)*size.height;canvas.drawCircle(Offset(x,y),3.2,Paint()..color=const Color(0xfff2a900));
   if(labels.length==pivots.length){final tp=TextPainter(text:TextSpan(text:labels[i],style:const TextStyle(color:Color(0xffffd166),fontSize:12,fontWeight:FontWeight.w900,shadows:[Shadow(color:Colors.black,blurRadius:3)])),textDirection:TextDirection.ltr)..layout();tp.paint(canvas,Offset((x-tp.width/2).clamp(0,size.width-tp.width),(y+(p.high?-19:5)).clamp(0,size.height-tp.height)));}
  }
 }
 @override bool shouldRepaint(covariant _WaveLabelPainter old)=>old.pivots!=pivots||old.labels!=labels||old.startIndex!=startIndex;
}

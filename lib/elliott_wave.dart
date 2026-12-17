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
  // First test corrective structures using their own pivot counts and rules.
  if(all.length>=6){
   final t=all.sublist(all.length-6);
   final legs=<double>[for(int i=1;i<t.length;i++)(t[i].price-t[i-1].price).abs()];
   final contracting=legs[2]<legs[0]&&legs[3]<legs[1]&&legs[4]<legs[2]&&
     ((t[0].high&&t[2].high&&t[4].high&&t[1].price<t[3].price&&t[3].price<t[5].price)||
      (!t[0].high&&!t[2].high&&!t[4].high&&t[1].price>t[3].price&&t[3].price>t[5].price));
   if(contracting){
    return _WaveCount(t,['0','A','B','C','D','E'],'CORRECTIVE',
     'Contracting triangle candidate (A–B–C–D–E): alternating swings contract and boundaries converge. Check larger-degree context; triangles usually precede the final motive leg.',
     t.first.price);
   }
  }
  if(all.length>=4){
   final p=all.sublist(all.length-4);
   final down=p[0].high&&!p[1].high&&p[2].high&&!p[3].high;
   final up=!p[0].high&&p[1].high&&!p[2].high&&p[3].high;
   if(down||up){
    final a=(p[1].price-p[0].price).abs();
    final b=(p[2].price-p[1].price).abs();
    final c=(p[3].price-p[2].price).abs();
    if(a>0&&b>0){
     final bRatio=b/a, cRatio=c/a;
     final beyondA=down?p[3].price<p[1].price:p[3].price>p[1].price;
     final flatB=bRatio>=.90;
     final zigzagB=bRatio>=.382&&bRatio<=.786;
     final flatC=flatB&&beyondA&&cRatio>=.618&&cRatio<=2.0;
     final zigzagC=zigzagB&&beyondA&&cRatio>=.618&&cRatio<=1.618;
     if(zigzagC||flatC){
      final kind=flatC?'FLAT':'ZIGZAG';
      final trend=down?'DOWN':'UP';
      return _WaveCount(p,['0','A','B','C'],'CORRECTIVE',
       '$kind correction candidate ($trend): B retracement \${(bRatio*100).toStringAsFixed(0)}%, C/A length \${(cRatio*100).toStringAsFixed(0)}%. Swing-level check only; internal 3-3-5 / 5-3-5 subdivisions need lower-degree data.',
       p.first.price);
     }
    }
   }
  }
  // Motive impulse: apply the core Elliott impulse constraints.
  final p=all.length>6?all.sublist(all.length-6):all;
  if(p.length<6)return _WaveCount(p,[],'—','Waiting for six confirmed daily pivots. No count is forced.',double.nan);
  final up=!p[0].high&&p[1].high&&!p[2].high&&p[3].high&&!p[4].high&&p[5].high;
  final dn=p[0].high&&!p[1].high&&p[2].high&&!p[3].high&&p[4].high&&!p[5].high;
  bool ok=false;String dir='—';double inv=double.nan;
  if(up){
   final w1=p[1].price-p[0].price,w3=p[3].price-p[2].price,w5=p[5].price-p[4].price;
   ok=p[2].price>p[0].price&&p[3].price>p[1].price&&p[4].price>p[1].price&&p[5].price>p[3].price&&w3>=math.min(w1,w5);
   dir='BULLISH';inv=p[0].price;
  }else if(dn){
   final w1=p[0].price-p[1].price,w3=p[2].price-p[3].price,w5=p[4].price-p[5].price;
   ok=p[2].price<p[0].price&&p[3].price<p[1].price&&p[4].price<p[1].price&&p[5].price<p[3].price&&w3>=math.min(w1,w5);
   dir='BEARISH';inv=p[0].price;
  }
  if(!ok)return _WaveCount(p,[],'—','No rule-valid impulse or clear ABC/triangle correction in the latest confirmed pivots. No forced labels.',double.nan);
  return _WaveCount(p,['0','1','2','3','4','5'],dir,'Provisional 1–5 impulse candidate: wave 2 does not pass wave 1 origin, wave 3 is not shortest, and wave 4 does not overlap wave 1 territory.',inv);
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
   const Text('Impulse + ABC zigzag/flat + contracting triangle checks • ZigZag 4% • last 180 daily candles',style:const TextStyle(color:Colors.white54,fontSize:10)),
   const SizedBox(height:4),const Text('Automated swing-level candidate, not a complete professional Elliott count. Internal subdivisions, diagonals, double/triple combinations and alternation require deeper multi-degree analysis; verify before trading.',style:TextStyle(color:Colors.white38,fontSize:10)),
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

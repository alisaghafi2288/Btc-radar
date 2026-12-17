import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

/// Rule-based Elliott candidate engine. It deliberately reports alternatives and
/// uncertainty: OHLC pivots cannot prove lower-degree 3/5 subdivisions.
class _Pivot {
  final int i; final double p; final bool high;
  const _Pivot(this.i,this.p,this.high);
}
class _Candidate {
  final String name,dir,notes;
  final List<_Pivot> pivots;
  final List<String> labels;
  final double score,invalidation;
  const _Candidate(this.name,this.dir,this.notes,this.pivots,this.labels,this.score,this.invalidation);
}
class ElliottWavePanel extends StatelessWidget {
  final List<double> opens,highs,lows,closes,fourHourCloses,oneHourCloses;
  const ElliottWavePanel({super.key,required this.opens,required this.highs,required this.lows,required this.closes,required this.fourHourCloses,required this.oneHourCloses});

  double _ratio(double a,double b)=>a.abs()<1e-9?0:b.abs()/a.abs();
  List<_Pivot> _zigzag(List<double> hi,List<double> lo,{double reversal=.035,int minBars=3}) {
    if(hi.length<12||hi.length!=lo.length)return [];
    final out=<_Pivot>[];
    int exi=0; double ex=hi[0]; bool seekLow=false,started=false;
    for(int i=1;i<hi.length;i++){
      if(!started){
        if(hi[i]>ex){ex=hi[i];exi=i;}
        if(lo[i]<=ex*(1-reversal)&&i-exi>=minBars){
          out.add(_Pivot(exi,ex,true)); ex=lo[i];exi=i;seekLow=false;started=true;
        }
      } else if(!seekLow){
        if(lo[i]<ex){ex=lo[i];exi=i;}
        if(hi[i]>=ex*(1+reversal)&&i-exi>=minBars){
          out.add(_Pivot(exi,ex,false));ex=hi[i];exi=i;seekLow=true;
        }
      } else {
        if(hi[i]>ex){ex=hi[i];exi=i;}
        if(lo[i]<=ex*(1-reversal)&&i-exi>=minBars){
          out.add(_Pivot(exi,ex,true));ex=lo[i];exi=i;seekLow=false;
        }
      }
    }
    if(out.isNotEmpty && out.last.i!=exi)out.add(_Pivot(exi,ex,seekLow));
    return out;
  }
  List<_Pivot> _closePivots(List<double> x,{double reversal=.025}) {
    if(x.length<20)return [];
    final h=List<double>.from(x),l=List<double>.from(x);
    return _zigzag(h,l,reversal:reversal,minBars:2);
  }
  bool _alternates(List<_Pivot> p) {
    if(p.length<6)return false;
    final a=(p[2].p-p[1].p).abs(),b=(p[4].p-p[3].p).abs();
    final d1=(p[2].i-p[1].i).abs().toDouble(),d2=(p[4].i-p[3].i).abs().toDouble();
    return (a-b).abs()/math.max(a,b)>.18 || (d1-d2).abs()/math.max(d1,d2)>.25;
  }
  String _fibNote(double r) {
    if(r>=.382&&r<=.5)return 'Fib retracement zone 38.2–50%';
    if(r>.5&&r<=.618)return 'Fib retracement zone 50–61.8%';
    if(r>.618&&r<=.786)return 'Deep Fib retracement 61.8–78.6%';
    if(r>=.9&&r<=1.0)return 'Near-complete retracement 90–100%';
    return 'Outside common retracement bands';
  }
  List<_Candidate> _scan(List<_Pivot> p,List<_Pivot> h4,List<_Pivot> h1) {
    final out=<_Candidate>[];
    if(p.length>=6){
      final q=p.sublist(p.length-6);
      final up=!q[0].high&&q[1].high&&!q[2].high&&q[3].high&&!q[4].high&&q[5].high;
      final dn=q[0].high&&!q[1].high&&q[2].high&&!q[3].high&&q[4].high&&!q[5].high;
      if(up||dn){
        final w1=(q[1].p-q[0].p).abs(),w2=(q[2].p-q[1].p).abs(),w3=(q[3].p-q[2].p).abs(),w4=(q[4].p-q[3].p).abs(),w5=(q[5].p-q[4].p).abs();
        final r2=_ratio(w1,w2),r4=_ratio(w3,w4),r3=_ratio(w1,w3);
        final rule2=up?q[2].p>q[0].p:q[2].p<q[0].p;
        final rule3=w3>=math.min(w1,w5);
        final overlap=up?q[4].p<=q[1].p:q[4].p>=q[1].p;
        final rule5=up?q[5].p>q[3].p:q[5].p<q[3].p;
        final base=rule2&&rule3&&rule5&&!overlap;
        if(base){
          final alt=_alternates(q);
          final fib=r3>=1.0&&r3<=2.618;
          final degree4=h4.length>=5,degree1=h1.length>=8;
          final score=(72+(fib?8:0)+(alt?7:0)+(degree4?4:0)+(degree1?4:0)).clamp(0,96).toDouble();
          out.add(_Candidate('Motive impulse 1–5',up?'BULLISH':'BEARISH',
            'Hard checks passed: wave 2 does not exceed origin of 1; wave 3 is not shortest; wave 4 does not overlap wave 1. Wave-2: ${(r2*100).toStringAsFixed(1)}%; wave-4: ${(r4*100).toStringAsFixed(1)}%. ${_fibNote(r2)}. Wave-3/1 extension: ${r3.toStringAsFixed(2)}. Alternation: ${alt?'present':'not clearly demonstrated'}. Lower timeframe pivot counts: 4h ${h4.length}, 1h ${h1.length}; internal subdivisions require further confirmation.',
            q,['0','1','2','3','4','5'],score,q[0].p));
        }
        // Leading/ending diagonal candidates allow wave-4 overlap and contracting wedge.
        final contraction=w5<w3&&w3<w1;
        final wedge=up?(q[5].p-q[3].p)<(q[3].p-q[1].p):(q[3].p-q[5].p)<(q[1].p-q[3].p);
        if(rule2&&overlap&&contraction&&wedge){
          out.add(_Candidate('Diagonal — leading/ending candidate',up?'BULLISH':'BEARISH',
            'Overlap is allowed for diagonals; legs contract and trend boundaries converge. To distinguish leading from ending, confirm position in larger-degree structure and internal 5-3-5-3-5 or 3-3-3-3-3 subdivisions on lower timeframes.',
            q,['0','1','2','3','4','5'],69,q[0].p));
        }
      }
    }
    // A-B-C correction family, including regular/expanded/running flats and zigzags.
    if(p.length>=4){
      final q=p.sublist(p.length-4);
      final dn=q[0].high&&!q[1].high&&q[2].high&&!q[3].high;
      final up=!q[0].high&&q[1].high&&!q[2].high&&q[3].high;
      if(dn||up){
        final a=(q[1].p-q[0].p).abs(),b=(q[2].p-q[1].p).abs(),c=(q[3].p-q[2].p).abs();
        final rb=_ratio(a,b),rc=_ratio(a,c),beyond=dn?q[3].p<q[1].p:q[3].p>q[1].p;
        final against=dn?q[2].p>q[0].p:q[2].p<q[0].p;
        if(rb>=.382&&rb<=.786&&beyond&&rc>=.618&&rc<=1.618){
          out.add(_Candidate('Zigzag ABC (5-3-5)',up?'UP':'DOWN',
            'B/A ${(rb*100).toStringAsFixed(1)}%; C/A ${rc.toStringAsFixed(2)}. Ratio geometry fits zigzag; validate 5-3-5 subdivisions.',
            q,['0','A','B','C'],82,q[0].p));
        }
        if(rb>=.9&&rb<=1.05&&beyond&&rc>=.618&&rc<=1.0){
          out.add(_Candidate('Regular flat ABC (3-3-5)',up?'UP':'DOWN',
            'B retraces 90–105% of A; C ends beyond A and is not materially extended. Validate 3-3-5 internal subdivisions.',
            q,['0','A','B','C'],80,q[0].p));
        }
        if(rb>=1.05&&beyond&&rc>1.0&&rc<=2.618){
          out.add(_Candidate('Expanded flat ABC (3-3-5)',up?'UP':'DOWN',
            'B exceeds the start of A and C extends beyond A. B/A ${rb.toStringAsFixed(2)}, C/A ${rc.toStringAsFixed(2)}. Check 3-3-5 subdivisions.',
            q,['0','A','B','C'],79,q[0].p));
        }
        if(rb>=1.0&&!beyond&&against&&rc>=.618&&rc<=1.0){
          out.add(_Candidate('Running flat ABC (3-3-5)',up?'UP':'DOWN',
            'B exceeds the start of A while C fails to reach the end of A. Rare pattern; require strong trend context and confirmed 3-3-5 subdivision.',
            q,['0','A','B','C'],65,q[0].p));
        }
      }
    }
    // Triangles: five alternating 3-wave legs; contracting, expanding and running variants.
    if(p.length>=6){
      final q=p.sublist(p.length-6);
      final alternating=List<bool>.generate(5,(i)=>q[i].high!=q[i+1].high).every((v)=>v);
      if(alternating){
        final highs=q.where((v)=>v.high).map((v)=>v.p).toList(),lows=q.where((v)=>!v.high).map((v)=>v.p).toList();
        if(highs.length==3&&lows.length==3){
          final hc=highs[2]-highs[0],lc=lows[2]-lows[0];
          final contracting=hc<0&&lc>0,expanding=hc>0&&lc<0;
          final running=(q[0].high?q[2].p>q[0].p:q[2].p<q[0].p);
          if(contracting||expanding||running){
            final kind=contracting?'Contracting triangle':expanding?'Expanding triangle':'Running triangle';
            out.add(_Candidate('$kind A–B–C–D–E (3-3-3-3-3)',contracting?'NEUTRAL':(q.last.high?'UP':'DOWN'),
              'Five alternating legs detected. Boundary behavior: ${contracting?'converging':expanding?'diverging':'running / irregular'}. Confirm each leg subdivides into three and verify triangle location (normally wave 4, B, or X); running/expanding forms are uncommon.',
              q,['A','B','C','D','E','E'],contracting?76:expanding?63:59,q.first.p));
          }
        }
      }
    }
    // W-X-Y / W-X-Y-X-Z combination candidates: two/three corrective complexes.
    for(final count in [7,9]){
      if(p.length<count){
        continue;
      }
      final q=p.sublist(p.length-count);
      final swings=List<double>.generate(count-1,(i)=>(q[i+1].p-q[i].p).abs());
      final alternates=List<bool>.generate(count-1,(i)=>q[i].high!=q[i+1].high).every((x)=>x);
      final net=(q.last.p-q.first.p).abs(),gross=swings.fold<double>(0,(a,b)=>a+b);
      if(alternates&&gross>0&&net/gross<.48){
        final labels=count==7?['0','W','X','Y','X','Y','Y']:['0','W','X','Y','X','Z','Z','Z','Z'];
        out.add(_Candidate(count==7?'Double combination W-X-Y candidate':'Triple combination W-X-Y-X-Z candidate',
          q.last.p>=q.first.p?'UP':'DOWN',
          'Complex corrective sequence with alternating connector swings and limited net progress. This is only a structural flag: each W/Y/Z must independently resolve as zigzag, flat or triangle; connectors X must be corrective.',
          q,labels,count==7?61:54,q.first.p));
      }
    }
    out.sort((a,b)=>b.score.compareTo(a.score));
    return out.take(3).toList();
  }

  // Scan the full available DAILY history. Lower timeframes are context only.
  List<_Candidate> _scanFullCycles(List<_Pivot> p,List<_Pivot> h4,List<_Pivot> h1) {
    final out=<_Candidate>[];
    for(int start=0;start+5<p.length;start++){
      final impulse=p.sublist(start,start+6);
      final up=!impulse[0].high&&impulse[1].high&&!impulse[2].high&&impulse[3].high&&!impulse[4].high&&impulse[5].high;
      final down=impulse[0].high&&!impulse[1].high&&impulse[2].high&&!impulse[3].high&&impulse[4].high&&!impulse[5].high;
      if(!up&&!down)continue;
      final w1=(impulse[1].p-impulse[0].p).abs(),w2=(impulse[2].p-impulse[1].p).abs();
      final w3=(impulse[3].p-impulse[2].p).abs(),w4=(impulse[4].p-impulse[3].p).abs();
      final w5=(impulse[5].p-impulse[4].p).abs();
      final rule2=up?impulse[2].p>impulse[0].p:impulse[2].p<impulse[0].p;
      final rule3=w3>=math.min(w1,w5);
      final overlap=up?impulse[4].p<=impulse[1].p:impulse[4].p>=impulse[1].p;
      final rule5=up?impulse[5].p>impulse[3].p:impulse[5].p<impulse[3].p;
      if(!(rule2&&rule3&&!overlap&&rule5))continue;
      final correction=<_Pivot>[impulse[5]];
      for(final pivot in p.skip(start+6)){
        if(correction.length>=6)break;
        if(pivot.high==correction.last.high)continue;
        correction.add(pivot);
      }
      final full=[...impulse,...correction.skip(1)];
      final labels=<String>['0','1','2','3','4','5'];
      String correctionType='Correction developing';
      String stage='Wave 5 completed; waiting for a confirmed corrective leg.';
      double score=70;
      if(correction.length>=2){labels.add('A');stage='Wave A identified; correction is developing.';score+=2;}
      if(correction.length>=3){labels.add('B');stage='Wave B identified; wave C is not yet confirmed.';score+=2;}
      if(correction.length>=4){
        labels.add('C');
        final a=(correction[1].p-correction[0].p).abs();
        final b=(correction[2].p-correction[1].p).abs();
        final c=(correction[3].p-correction[2].p).abs();
        final br=a==0?0:b/a,cr=a==0?0:c/a;
        final bBeyond=up?correction[2].p>correction[0].p:correction[2].p<correction[0].p;
        final cBeyond=up?correction[3].p<correction[1].p:correction[3].p>correction[1].p;
        if(br>=.382&&br<=.786&&!bBeyond&&cBeyond&&cr>=.618&&cr<=1.618){
          correctionType='Zigzag ABC candidate (5-3-5)';score+=12;
        }else if(br>=.9&&br<=1.05&&cBeyond&&cr>=.618&&cr<=1.0){
          correctionType='Regular flat ABC candidate (3-3-5)';score+=10;
        }else if(br>1.05&&bBeyond&&cBeyond&&cr>1&&cr<=2.618){
          correctionType='Expanded flat ABC candidate (3-3-5)';score+=9;
        }else if(br>=1&&!cBeyond&&cr>=.618&&cr<=1){
          correctionType='Running flat candidate (3-3-5)';score+=5;
        }else{
          correctionType='ABC-shaped correction; subtype unconfirmed';
        }
        stage='A-B-C pivots detected; validate internal subdivisions before treating the correction as complete.';
      }
      if(correction.length==5){labels.add('D');stage='Triangle-like correction through D; E is not yet confirmed.';}
      if(correction.length>=6){
        labels.addAll(['D','E']);
        final highs=correction.where((v)=>v.high).map((v)=>v.p).toList();
        final lows=correction.where((v)=>!v.high).map((v)=>v.p).toList();
        if(highs.length==3&&lows.length==3){
          final contracting=highs[2]<highs[0]&&lows[2]>lows[0];
          final expanding=highs[2]>highs[0]&&lows[2]<lows[0];
          if(contracting||expanding){
            correctionType=contracting?'Contracting triangle A-B-C-D-E candidate':'Expanding triangle A-B-C-D-E candidate';
            stage='Five alternating triangle legs detected; internal 3-wave subdivisions still need confirmation.';
            score+=8;
          }else{correctionType='Five-leg correction; triangle subtype unconfirmed';}
        }
      }
      final fib=w3/w1;
      final alt=_alternates(impulse);
      final notes='Complete historical daily impulse 1–5 followed by its subsequent correction. ${up?'Bullish':'Bearish'} impulse hard rules pass; wave-2 ${(w2/w1*100).toStringAsFixed(1)}%, wave-3/wave-1 ${fib.toStringAsFixed(2)}, wave-4/wave-3 ${(w4/w3*100).toStringAsFixed(1)}%. Alternation: ${alt?'present':'not clear'}. Correction: $correctionType. $stage 4H/1H are supporting context only (4H pivots: ${h4.length}; 1H pivots: ${h1.length}); the displayed count and labels are DAILY.';
      out.add(_Candidate('Complete impulse 1–5 + correction',up?'BULLISH':'BEARISH',notes,full,labels,score.clamp(0,96).toDouble(),impulse[0].p));
    }
    out.sort((a,b){
      final byEnd=b.pivots.last.i.compareTo(a.pivots.last.i);
      return byEnd!=0?byEnd:b.score.compareTo(a.score);
    });
    return out.take(3).toList();
  }

  @override Widget build(BuildContext context){
    final n=closes.length,start=0;
    if(n<20||opens.length<closes.length||highs.length<closes.length||lows.length<closes.length)return const SizedBox.shrink();
    final raw=_zigzag(highs.sublist(start),lows.sublist(start));
    final p=raw.map((v)=>_Pivot(v.i+start,v.p,v.high)).toList();
    final h4=_closePivots(fourHourCloses),h1=_closePivots(oneHourCloses);
    final fullCycles=_scanFullCycles(p,h4,h1);
    final candidates=fullCycles.isNotEmpty?fullCycles:_scan(p,h4,h1);
    // The active count is anchored to the latest DAILY candle, not merely
    // the last confirmed ZigZag pivot. A live leg is provisional by definition.
    final primaryForDisplay=candidates.isEmpty?null:candidates.first;
    var displayPivots=<_Pivot>[...(primaryForDisplay?.pivots??[])];
    var displayLabels=<String>[...(primaryForDisplay?.labels??[])];
    String currentPosition='Unconfirmed — no complete rule-valid parent count.';
    String subwavePosition='Lower-degree subdivision not confirmed.';
    if(primaryForDisplay!=null && displayPivots.isNotEmpty){
      final isFullCycle=primaryForDisplay.name=='Complete impulse 1–5 + correction';
      final completedCorrectionLegs=math.max(0,displayLabels.length-6).toInt();
      const correctionNames=['A','B','C','D','E'];
      if(isFullCycle && completedCorrectionLegs<correctionNames.length){
        currentPosition='Wave ${correctionNames[completedCorrectionLegs]} developing (provisional)';
      }else if(isFullCycle){
        currentPosition='A–B–C–D–E pivots detected; next higher-degree position unconfirmed';
      }else{
        currentPosition='Current daily leg is marked NOW; parent degree is not fully confirmed';
      }

      // Count smaller daily swings inside the active parent leg. This is a
      // subdivision candidate, never presented as a confirmed 1–5 count.
      final parentStart=displayPivots.last.i.clamp(0,closes.length-1).toInt();
      final lowerStart=math.max(0,parentStart-120).toInt();
      final lower=_zigzag(highs.sublist(lowerStart),lows.sublist(lowerStart),
          reversal:.012,minBars:2);
      final lowerPivots=lower.map((v)=>_Pivot(v.i+lowerStart,v.p,v.high))
          .where((v)=>v.i>=parentStart).toList();
      const roman=['i','ii','iii','iv','v'];
      final subIndex=lowerPivots.length.clamp(0,4).toInt();
      subwavePosition=lowerPivots.isEmpty
          ?'Lower degree: insufficient confirmed daily swings; wave (i) is not yet countable'
          : lowerPivots.length>=5
              ?'Possible subwave (v) completed; next corrective leg may be (a) — provisional'
              :'Possible subwave (${roman[subIndex]}) developing — provisional; internal structure needs validation';

      // Always put the final daily close on the plotted path. Do not assign a
      // numbered wave when the parent count itself is not structurally valid.
      final last=displayPivots.last;
      if(last.i==closes.length-1){
        displayPivots[displayPivots.length-1]=_Pivot(last.i,closes.last,last.high);
        if(displayLabels.isNotEmpty)displayLabels[displayLabels.length-1]='${displayLabels.last} NOW';
        if(isFullCycle){
          if(completedCorrectionLegs==0){
            currentPosition='Wave 5 ends at the latest daily candle; Wave A is next';
          }else if(completedCorrectionLegs<=correctionNames.length){
            final ended=correctionNames[completedCorrectionLegs-1];
            currentPosition=completedCorrectionLegs<correctionNames.length
                ?'Wave $ended ends at the latest daily candle; Wave ${correctionNames[completedCorrectionLegs]} is next'
                :'Wave E ends at the latest daily candle; next higher-degree position is unconfirmed';
          }
        }
      }else{
        displayPivots.add(_Pivot(closes.length-1,closes.last,closes.last>=last.p));
        displayLabels.add('NOW');
      }
    }else{
      // Even when no Elliott structure passes, the latest candle remains visible.
      displayPivots=[_Pivot(closes.length-1,closes.last,closes.last>=closes[closes.length-2])];
      displayLabels=['NOW — unconfirmed'];
    }
    final bars=<CandlestickSpot>[for(int i=start;i<closes.length;i++)CandlestickSpot(x:(i-start).toDouble(),open:opens[i],high:highs[i],low:lows[i],close:closes[i])];
    final lo=bars.map((v)=>v.low).reduce(math.min),hi=bars.map((v)=>v.high).reduce(math.max),span=math.max(1.0,hi-lo).toDouble();
    final primary=candidates.isEmpty?null:candidates.first;
    return Card(child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('ELLIOTT WAVE — CURRENT DAILY POSITION',style:TextStyle(fontSize:12,letterSpacing:1.0,fontWeight:FontWeight.bold)),
      const SizedBox(height:6),
      Text(primary==null?'NO RULE-VALID COUNT FOUND':'PRIMARY: ${primary.name} • ${primary.dir}',style:const TextStyle(fontWeight:FontWeight.w900,color:Color(0xffffd166))),
      Text('DAILY history: ${closes.length} candles • Daily pivots: ${p.length} • 4H/1H: validation context only',style:const TextStyle(color:Colors.white60,fontSize:10)),
      const SizedBox(height:5),
      Text('CURRENT DAILY POSITION: $currentPosition',style:const TextStyle(color:Color(0xff42d9f5),fontSize:12,fontWeight:FontWeight.w900)),
      Text('SUBWAVE: $subwavePosition',style:const TextStyle(color:Color(0xffffd166),fontSize:11,fontWeight:FontWeight.w700)),
      const Text('NOW is always the latest available DAILY candle. Numbered subwaves are provisional until their internal structure validates.',style:TextStyle(color:Colors.white54,fontSize:10)),
      const SizedBox(height:10),
      SizedBox(height:240,child:Stack(children:[
        Positioned.fill(child:CandlestickChart(CandlestickChartData(candlestickSpots:bars,minX:0,maxX:math.max(1,bars.length-1).toDouble(),minY:lo-span*.07,maxY:hi+span*.07,gridData:const FlGridData(show:false),titlesData:const FlTitlesData(show:false),borderData:FlBorderData(show:false),candlestickTouchData:CandlestickTouchData(enabled:true,touchTooltipData:CandlestickTouchTooltipData(fitInsideHorizontally:true,fitInsideVertically:true))))),
        Positioned.fill(child:IgnorePointer(child:CustomPaint(painter:_ElliottPainter(pivots:displayPivots,labels:displayLabels,start:start,min:lo-span*.07,max:hi+span*.07,maxX:math.max(1,bars.length-1).toDouble())))),
      ])),
      if(candidates.isEmpty)const Text('No complete candidate passed the current structural filters. No wave labels are forced.',style:TextStyle(color:Colors.orangeAccent,fontSize:11)),
      for(int i=0;i<candidates.length;i++)Padding(padding:const EdgeInsets.only(top:9),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('${i==0?'PRIMARY':i==1?'ALTERNATE 1':'ALTERNATE 2'} • ${candidates[i].name} • ${candidates[i].score.toStringAsFixed(0)}/100',style:const TextStyle(fontWeight:FontWeight.bold,color:Color(0xffffd166),fontSize:11)),
        Text(candidates[i].notes,style:const TextStyle(color:Colors.white70,fontSize:10)),
        Text('Invalidation / origin: ${candidates[i].invalidation.toStringAsFixed(2)}',style:const TextStyle(color:Colors.orangeAccent,fontSize:10)),
      ])),
      const SizedBox(height:8),
      const Text('Daily full-history impulse scan • 1–5 hard rules • post-wave-5 correction scan • zigzag/flat/triangle candidates • alternation and Fibonacci context.',style:TextStyle(color:Colors.white54,fontSize:10)),
      const Text('DISPLAY RULE: The chart and all wave labels use DAILY candles only. 4H and 1H are supporting validation inputs and are never shown as the final Elliott count. Scores rank structural fit; they are not probabilities. Internal 3/5 subdivisions and exact correction taxonomy still require confirmation.',style:TextStyle(color:Colors.orangeAccent,fontSize:10)),
    ])));
  }
}
class _ElliottPainter extends CustomPainter{
  final List<_Pivot> pivots;final List<String> labels;final int start;final double min,max,maxX;
  _ElliottPainter({required this.pivots,required this.labels,required this.start,required this.min,required this.max,required this.maxX});
  @override void paint(Canvas canvas,Size size){
    if(pivots.isEmpty||max<=min)return;
    final line=Paint()..color=const Color(0xfff2a900)..strokeWidth=1.5;
    for(int i=1;i<pivots.length;i++){
      final a=pivots[i-1],b=pivots[i];
      final x1=(a.i-start)/maxX*size.width,x2=(b.i-start)/maxX*size.width;
      final y1=size.height-(a.p-min)/(max-min)*size.height,y2=size.height-(b.p-min)/(max-min)*size.height;
      canvas.drawLine(Offset(x1,y1),Offset(x2,y2),line);
    }
    for(int i=0;i<pivots.length&&i<labels.length;i++){
      final p=pivots[i],x=(p.i-start)/maxX*size.width,y=size.height-(p.p-min)/(max-min)*size.height;
      canvas.drawCircle(Offset(x,y),3,Paint()..color=const Color(0xffffd166));
      final tp=TextPainter(text:TextSpan(text:labels[i],style:const TextStyle(color:Color(0xffffd166),fontSize:11,fontWeight:FontWeight.bold)),textDirection:TextDirection.ltr)..layout();
      tp.paint(canvas,Offset((x-tp.width/2).clamp(0,size.width-tp.width),(y+(p.high?-17:4)).clamp(0,size.height-tp.height)));
    }
  }
  @override bool shouldRepaint(covariant _ElliottPainter old)=>old.pivots!=pivots||old.labels!=labels||old.start!=start;
}

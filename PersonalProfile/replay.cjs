// Independent audit reader. Does not import the scheduler or decision code.
'use strict';
const assert=require('node:assert/strict');
function auditTuning(log){
  const {base,proposal,history,exposures}=log;
  const eq=[-1.5,0,1.5];
  const options={bass:eq,presence:eq,air:eq,width:[.85,1,1.15],crossfeed:[0,.2,.4],space:[0,.5,1]};
  const result={...base};
  assert.equal(history.length,21);assert.equal(exposures.length,21);
  assert.equal(log.clips.length,6);
  for(const [i,c] of log.clips.entries()){
    assert(Number.isSafeInteger(c.source)&&c.source>=0);
    assert(Number.isFinite(c.startSeconds)&&c.startSeconds>=0);
    const start=Math.round(c.startSeconds*48000);
    assert(Number.isSafeInteger(start));
    assert(!log.clips.slice(0,i).some(t=>t.source===c.source&&
      Math.abs(Math.round(t.startSeconds*48000)-start)<480000));
  }
  assert(new Set(log.clips.map(c=>c.source)).size<=3);
  for(const [i,t] of history.entries()){
    const e=exposures[i];
    assert([e.secondsA,e.secondsB].every(n=>Number.isFinite(n)&&n>=1.5));
    assert.equal(typeof e.equivalent,'boolean');
    assert(['a','b','tie'].includes(t.raw));
    assert.equal(t.vote,e.equivalent?'tie':t.raw);
    assert.equal(t.reason,e.equivalent?'equivalent':t.raw==='tie'?'no_preference':null);
    assert.equal(t.stage,i<18?'single':'combined');
    assert.equal(t.clip,i<18?Math.floor(i/6):i-15);
    if(i<18){
      assert(Object.hasOwn(options,t.key));assert.notEqual(t.a[t.key],t.b[t.key]);
      for(const side of ['a','b'])assert.deepEqual(t[side],{...base,[t.key]:t[side][t.key]});
    }
  }
  for(const [key,values] of Object.entries(options)){
    const pairs=history.slice(0,18).filter(t=>t.key===key);
    assert.equal(pairs.length,3);assert.equal(new Set(pairs.map(t=>t.clip)).size,3);
    for(const side of ['a','b'])assert.deepEqual(pairs.map(t=>t[side][key]).sort(),values.slice().sort());
    const wins=pairs.filter(t=>t.vote!=='tie').map(t=>t[t.vote][key]);
    for(const v of values)if(wins.filter(n=>n===v).length===2)result[key]=v;
  }
  assert.deepEqual(result,proposal);
  let wins=0,ties=0;
  for(const t of history.slice(18)){
    const side=require('node:util').isDeepStrictEqual(t.a,base)?'b':'a';
    assert.deepEqual(t[side],proposal);
    assert.deepEqual(t[side==='a'?'b':'a'],base);
    if(t.vote===side)wins++;
    if(t.vote==='tie')ties++;
  }
  assert.deepEqual([log.proposedWins,log.baselineWins,log.finalTies,log.suggested],[wins,3-wins-ties,ties,wins>=2]);
}
function replay(log){
  auditTuning(log);
  const {base,proposal,protocol:p,verification:v}=log;
  assert.equal(log.format,'aeq.preference.v2');
  assert.equal(log.status,'complete');
  assert(log.headphones.trim()&&log.attempt);
  assert.equal(log.sampleRate,48000);
  assert.equal(base.boost,proposal.boost);
  assert.notDeepEqual(base,proposal);
  assert.deepEqual([p.version,p.threshold,p.denominator,p.seconds,p.matching],[1,10,12,10,'BS.1770 stereo']);
  for(const list of [p.clips,v.history,v.schedule,v.exposures])assert.equal(list.length,12);
  assert(new Set(p.clips.map(c=>c.source)).size>=3);
  for(const kind of ['Quiet','Build','Peak']){
    const group=p.clips.filter(c=>c.kind===kind);
    assert.equal(group.length,4);assert(new Set(group.map(c=>c.source)).size>=2);
  }
  for(const [i,c] of p.clips.entries()){
    assert(Number.isSafeInteger(c.source)&&c.source>=0&&Number.isSafeInteger(c.startSeconds)&&c.startSeconds>=0&&c.startSeconds%10===0);
    assert(!log.clips.some(t=>t.source===c.source));
    assert(!p.clips.slice(0,i).some(t=>t.source===c.source&&Math.abs(c.startSeconds-t.startSeconds)<10));
  }
  assert.deepEqual(v.schedule.map(s=>s.clip).sort((a,b)=>a-b),Array.from({length:12},(_,i)=>i));
  let wins=0,losses=0,ties=0,equivalent=0;
  for(const [i,h] of v.history.entries()){
    const {raw,counted,reason,...plan}=h;
    assert.deepEqual(plan,v.schedule[i]);
    assert(['a','b'].includes(plan.side)&&['a','b','tie'].includes(raw));
    assert.deepEqual(plan[plan.side],proposal);
    assert.deepEqual(plan[plan.side==='a'?'b':'a'],base);
    const e=v.exposures[i];
    assert([e.secondsA,e.secondsB].every(t=>Number.isFinite(t)&&t>=1.5));
    const {input,raw:dsp,pre,post,trims,sharedDb,delayFrames}=e.metrics;
    const pair=[plan.a,plan.b];
    // Reports produced before EQ began sharing the limiter only delayed
    // Space and Boost. Accept either complete timing convention.
    const expected=pair.map(t=>t.preset!=='flat'||t.bass||t.presence||
      (t.air&&10000<.495*log.sampleRate)||t.width!==1||t.crossfeed||t.space||t.boost?32:0);
    if(!delayFrames.every((n,k)=>n===expected[k]))
      assert.deepEqual(delayFrames,pair.map(t=>t.space||t.boost?32:0));
    else assert.deepEqual(delayFrames,expected);
    assert.equal(dsp.length,2);
    assert.equal(pre.length,2);assert.equal(post.length,2);
    for(const m of [input,...dsp,...pre,...post])
      assert([m.rms,m.samplePeak,m.lufs,m.dbTP].every(Number.isFinite)&&m.rms>0);
    assert(sharedDb<=0&&Math.max(...trims)===0);
    assert(Math.abs(post[0].lufs-post[1].lufs)<=.2&&post.every(m=>m.dbTP<=-1));
    for(let k=0;k<2;k++){
      const delta=trims[k]+sharedDb;
      assert(Math.abs(20*Math.log10(post[k].rms/pre[k].rms)-delta)<.001);
      assert.equal(k?e.attenuationB_dB:e.attenuationA_dB,delta);
    }
    assert.equal(typeof e.equivalent,'boolean');
    if(e.equivalent){equivalent++;assert.deepEqual([counted,reason],['tie','equivalent'])}
    else if(raw==='tie'){ties++;assert.deepEqual([counted,reason],['tie','no_preference'])}
    else if(raw===plan.side){wins++;assert.deepEqual([counted,reason],['candidate',null])}
    else {losses++;assert.deepEqual([counted,reason],['base',null])}
  }
  const decision={wins,losses,ties,equivalent,complete:true,confirmed:wins>=10};
  assert.deepEqual(v.decision,decision);
  assert.deepEqual(log.profile,decision.confirmed?proposal:base);
  assert(Array.isArray(log.interruptions));
  if(log.interruptions.length)console.warn('Output interrupted. Manual reconfirmations:',log.interruptions.length);
  return decision;
}
module.exports=replay;
if(require.main===module)console.log(replay(JSON.parse(require('node:fs').readFileSync(process.argv[2],'utf8'))));

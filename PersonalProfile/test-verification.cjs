'use strict';
const assert=require('node:assert/strict'),fs=require('node:fs');
const P=require('./session'),Renderer=require('./render');
const wasm=fs.readFileSync(__dirname+'/../AEQ-Blind-AB.html','utf8').match(/const aeqWasm='([^']+)'/)[1];
const r=new Renderer(new WebAssembly.Module(Buffer.from(wasm,'base64')));
const flat={preset:'flat',bass:0,presence:0,air:0,width:1,crossfeed:0,space:0,boost:0};
const {space,boost,...legacy}=flat;
assert.deepEqual(Renderer.parseTone(JSON.stringify(legacy)),flat);
const saved={...flat,space:.32,boost:.43};
assert.deepEqual(Renderer.parseTone(JSON.stringify(saved)),saved);
for(const invalid of [{...legacy,space},{...saved,extra:1},{...saved,bass:'1'},{...saved,boost:null},{...saved,width:2}])
  assert.throws(()=>Renderer.parseTone(JSON.stringify(invalid)));
const rate=48000,db=x=>10*Math.log10(x);
function energy(x){let s=0;for(const v of x)s+=v*v;return s/x.length}
function residual(a,b){
  assert(energy(a)>0);
  return db(energy(a.map((x,i)=>x-b[i]))/energy(a));
}
function stats(x){
  const rms=db(energy(x)),peak=db(x.reduce((p,v)=>Math.max(p,v*v),0));
  return {rms,peak,crest:peak-rms};
}
const sine=(step=false)=>Float32Array.from({length:3*rate},(_,i)=>
  (step&&i>=rate&&i<2*rate?.85:.05)*Math.sin(2*Math.PI*997*i/rate));
for(const step of [false,true]){
  const x=sine(step),boost={...flat,boost:1};
  const {a,b,equivalent}=r.pair(x,x,rate,flat,boost);
  const raw=r.pair(x,x,rate,boost,boost).a[0];
  const delta=residual(a[0],b[0]),fault=residual(a[0],raw);
  console.log({step,delta,fault});
  assert.equal(delta<=-80,!step);assert.equal(equivalent,!step);
  if(!step)assert(fault>-80);
  if(step)for(const start of [.25,1.25]){
    const cut=y=>stats(y.slice(start*rate,(start+.5)*rate));
    const input=cut(x),output=cut(raw);
    console.log({start,input,output,afterA:cut(a[0]),afterB:cut(b[0]),guardLoss:input.rms+db(1.6**2)-output.rms});
    assert.equal(output.rms-input.rms<3,start>1);
  }
}
function ff(ch,gain=1){
  const input=new Float32Array(2*ch[0].length);
  ch.forEach((v,k)=>v.forEach((x,i)=>input[2*i+k]=x*gain));
  const log=require('node:child_process').spawnSync('ffmpeg',['-hide_banner','-f','f32le','-ar','48000','-ac','2','-i','pipe:0',
    '-af','ebur128=peak=true:framelog=verbose','-f','null','-'],{input,stdio:['pipe','pipe','pipe']});
  assert.equal(log.status,0);
  const summary=log.stderr.toString().split('Summary:').at(-1);
  return {lu:+summary.match(/I:\s+([-0-9.]+) LUFS/)[1],tp:+summary.match(/Peak:\s+([-0-9.]+) dBFS/)[1]};

}
const x=sine(),zero=new Float32Array(x.length);
for(const [kind,l,h] of [['L',x,zero],['R',zero,x],['mono',x,x],['anti',x,x.map(v=>-v)]]){
  const tone={...flat,width:1.15,crossfeed:.2,space:1};
  const [a,b]=r.pair(l,h,rate,tone,tone).a;
  const ms=(l,h)=>[1,-1].map(s=>db(energy(l.map((v,i)=>(v+s*h[i])/2))));
  const before=ms(...r.pair(l,h,rate,flat,flat).a),after=ms(a,b);
  console.log(kind,before,after);
  if(kind==='mono')assert(after[1]<after[0]-20);
  if(kind==='anti')assert.equal(after[0],-Infinity);
  else assert(Math.abs(after[0]-before[0]-db(.96**4))<.01);
  if(kind!=='mono')assert(Math.abs(after[1]-before[1]-db(.96**4))>.01);
}
const loud=Float32Array.from({length:480000},(_,i)=>.99*Math.sin(2*Math.PI*997*i/rate));
const pair=r.pair(loud,loud.map(v=>v*.8),rate,flat,{...flat,width:1.15},true);
const a=ff(pair.a),b=ff(pair.b),bad=ff(pair.b,10**.05);
console.log({a,b,bad,metrics:pair.metrics});
const valid=(a,b)=>Math.abs(a.lu-b.lu)<=.2&&Math.max(a.tp,b.tp)<=-1;
assert(valid(a,b));assert(!valid(a,bad)&&Math.abs(a.lu-bad.lu)>.2);
assert(pair.metrics.sharedDb===0 && pair.metrics.trims[0]<-2 && pair.metrics.trims[1]===0);
assert(pair.metrics.raw[0].dbTP> -1 && pair.metrics.raw[1].dbTP<=-1);
assert.deepEqual(pair.metrics.delayFrames,[0,32]);
const transient=new Float32Array(144000);
transient.set(loud.subarray(0,144000).map(v=>v*.1));transient[0]=1;
const edge=r.pair(transient,transient,rate,flat,flat,true);
assert.equal(edge.metrics.raw[0].samplePeak,1);
assert(edge.metrics.pre[0].samplePeak<.11);
assert.throws(()=>r.pair(x.map(v=>v*.001),x.map(v=>v*.001),rate,flat,flat,true));
// Intersample overs above the largest sample require true-peak headroom.
const inter=loud.map((_,i)=>Math.sin(Math.PI*i/2+Math.PI/4)*1.12);
const ip=r.pair(inter,inter,rate,flat,flat,true);
assert(ip.metrics.pre[0].samplePeak<.8&&ip.metrics.pre[0].dbTP>.8);
assert(ip.metrics.sharedDb< -2);
const peak=ff(ip.a);
assert(peak.tp<=-1);
console.log('Intersample control',ip.metrics.pre[0],peak);
// Inject a post-match fault in a disposable copy of the real module.
const injected=fs.readFileSync(__dirname+'/render.js','utf8').replace('channel[j]*=gain;',
  'channel[j]*=gain*(i===1?10**.05:1);');
const sandbox={module:{exports:{}},Float32Array};
require('node:vm').runInNewContext(injected,sandbox);
const broken=new sandbox.module.exports(new WebAssembly.Module(Buffer.from(wasm,'base64')));
assert.throws(()=>broken.pair(x,x,rate,flat,flat,true),/outside limits/);
const aa=r.pair(loud,loud,rate,flat,flat,true);
const forced=P.score('a','a',aa.equivalent);
assert.deepEqual(forced,{raw:'a',counted:'tie',reason:'equivalent'});
const row=(vote,side='a',eq=false)=>({...P.score(vote,side,eq),side});
const repeat=(vote,n=12)=>Array.from({length:n},()=>row(vote));
let pass=0;
for(let mask=0;mask<4096;mask++){
  const rows=Array.from({length:12},(_,i)=>row(mask>>i&1?'a':'b'));
  const d=P.decide(rows);
  pass+=Number(d.confirmed);
  assert.deepEqual(P.decide(rows.map(t=>row(t.raw==='a'?'b':'a','b'))),d);
}
assert.equal(pass,79);
for(const rows of [repeat('a',9).concat(repeat('b',3)),repeat('tie'),repeat('a',11),
  Array.from({length:12},()=>row('a','a',true))])assert(!P.decide(rows).confirmed);
assert.equal(P.decide(Array(12).fill(forced)).wins,0);
const existing={...flat,boost:.43,air:2};
const s=P.newSession(existing);
while(s.current){
  assert(s.current.a.boost===.43&&s.current.b.boost===.43);
  s.answer('a',true);
}
assert.equal(s.index,18);
assert.deepEqual(s.report().proposal,existing);
console.log('PASS 79/4096, swap, forced A/A, fixed Boost and incomplete sessions');
const split=[0,1,2,3].flatMap(source=>[
  {source,offset:0,rise:9,level:-20},
  ...[10,20].map(offset=>({source,offset,rise:0,level:source<2?-30:-12}))
]);
const bySource=P.select(split);
for(const c of bySource.filter(c=>c.rise===0))assert.equal(c.kind,c.source<2?'Quiet':'Peak');
assert.throws(()=>P.select(split.map(c=>({...c,level:-20}))));
async function sections(){
  const sources=[],pool=[],seen=new Set();
  for(let f=0;f<4;f++){
    const pcm=Float32Array.from({length:rate*40},(_,i)=>{
      const t=i/rate;
      return Math.sin(2*Math.PI*(170+f*128)*t)*(t<10?.01:t<20?.01+.018*(t-10):t<30?.3:0);
    });
    const buffer={numberOfChannels:2,length:pcm.length,sampleRate:rate,getChannelData:()=>pcm};
    await P.register(buffer,seen);sources.push(buffer);
    pool.push(...P.sections(buffer,f));
  }
  await assert.rejects(P.register({...sources[0]},seen),/Duplicate/);
  assert.throws(()=>P.select(pool.slice(0,9)));
  const clips=P.select(pool);
  const proposal={...flat,bass:1.5,air:-1.5,width:1.15,crossfeed:.2,space:.5};
  const trial=P.verification(flat,proposal,clips);
  const exposures=[];
  let maxLU=0,maxTP=-Infinity;
  while(trial.current){
    const t=trial.current,c=clips[t.clip];
    assert.equal(c.kind,['Quiet','Build','Peak'][c.offset/10]);
    const q=r.pair(c.left,c.right,rate,t.a,t.b,true),a=ff(q.a),b=ff(q.b);
    assert(valid(a,b));
    assert.deepEqual(q.metrics.delayFrames,t.side==='a'?[32,0]:[0,32]);
    maxLU=Math.max(maxLU,Math.abs(a.lu-b.lu));maxTP=Math.max(maxTP,a.tp,b.tp);
    for(const [k,m] of [a,b].entries()){
      assert(Math.abs(m.lu-q.metrics.post[k].lufs)<.15);
      assert(Math.abs(m.tp-q.metrics.post[k].dbTP)<.2);
    }
    exposures.push({secondsA:2,secondsB:2,equivalent:q.equivalent,metrics:q.metrics,
      attenuationA_dB:q.trimA,attenuationB_dB:q.trimB});
    trial.answer(trial.index<10?t.side:'tie',q.equivalent);
  }
  const tune=P.newSession(flat);
  const training=[];
  while(tune.current){
    const t=tune.current,k=t.key;
    const raw=k?(proposal[k]===flat[k]?'tie':t.a[k]===proposal[k]?'a':t.b[k]===proposal[k]?'b':'tie'):'tie';
    tune.answer(raw);training.push({secondsA:2,secondsB:2,equivalent:false});
  }
  const log={...tune.report(),profile:proposal,interruptions:[],sampleRate:rate,headphones:'Fixture',attempt:'QA',
    exposures:training,clips:Array.from({length:6},(_,i)=>({source:4,startSeconds:i*10})),
    status:'complete',format:'aeq.preference.v2',verification:{...trial.report(),exposures},
    protocol:{version:1,threshold:10,denominator:12,seconds:10,matching:'BS.1770 stereo',
      clips:clips.map(({source,kind,offset})=>({source,kind,startSeconds:offset}))}};
  const replay=require('./replay.cjs');
  assert(replay(JSON.parse(JSON.stringify(log))).confirmed);
  for(const corrupt of [l=>l.profile=flat,l=>l.history.pop(),l=>l.clips=Array(6).fill({}),
    l=>l.clips[2].startSeconds=11,l=>l.clips[0].source=-1,l=>l.history[1].a.boost=.2,l=>l.verification.history[0].raw="tie",l=>l.verification.history[0].side="x",l=>l.verification.history.pop(),l=>l.verification.exposures[0].metrics.post[0].lufs++,
    l=>l.verification.decision.wins++,l=>l.protocol.clips[0].source=4]){
    const copy=structuredClone(log);corrupt(copy);assert.throws(()=>replay(copy));
  }
  console.log('PASS 12 independent FFmpeg pairs, duplicate and corruption controls',{maxLU,maxTP});
}
sections().catch(err=>{console.error(err);process.exitCode=1});

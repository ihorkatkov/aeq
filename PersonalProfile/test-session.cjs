'use strict';
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const assert=require('node:assert/strict');
const pref=require('./session.js');
function rng(seed){return ()=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296)}
function testPlan(seed,mode){
  const s=pref.newSession('clarity',rng(seed));
  const order={bass:[1.5,0,-1.5],presence:[0,1.5,-1.5],air:[-1.5,0,1.5],
               width:[1.15,.85,1],crossfeed:[.2,.4,0],space:[1,.5,0]};
  assert.throws(()=>s.report());
  assert.throws(()=>s.answer('skip'));
  while(s.current){
    const t=s.current;
    if(t.stage==='single'){
      assert.equal(pref.keys.filter(k=>t.a[k]!==t.b[k]).length,1);
      const o=order[t.key];
      const best=o.indexOf(t.a[t.key])<o.indexOf(t.b[t.key])?'a':'b';
      s.answer(mode==='none'?'tie':mode==='fixed'?'a':best);
    }else{
      const candidate=t.a.bass===1.5?'a':'b';
      s.answer(mode==='accept'?candidate:mode==='reject'?(candidate==='a'?'b':'a'):'tie');
    }
  }
  const r=s.report();
  assert.throws(()=>s.answer('b'));
  for(const key of pref.keys){
    const pairs=r.history.filter(x=>x.key===key);
    assert.equal(pairs.length,3);
    assert.equal(new Set(pairs.map(t=>t.clip)).size,3);
    for(const k of ['a','b'])assert.equal(new Set(pairs.map(t=>t[k][key])).size,3);
    assert.equal(r.profile[key],mode==='accept'?order[key][0]:r.base[key]);
  }
  assert.equal(r.history.length,mode==='fixed'||mode==='none'?18:21);
  if(r.history.length===21)assert.deepEqual(r.history.slice(18).map(t=>t.clip),[3,4,5]);
  assert.equal(r.suggested,mode==='accept');
}
for(let seed=1;seed<61;seed++){
  for(const mode of ['none','fixed','accept','reject','tie'])testPlan(seed,mode);
}
function audioBuffer(rate=8000){
  const l=Float32Array.from({length:rate*60},(_,i)=>.12*Math.sin(.28*i));
  const r=Float32Array.from({length:l.length},(_,i)=>.15*Math.sin(.19*i));
  return {length:l.length,sampleRate:rate,numberOfChannels:2,getChannelData:i=>i?r:l};
}
const buf=audioBuffer();
const cuts=pref.clipsOf(buf,6);assert.equal(cuts.length,6);
assert.equal(new Set(cuts.map(c=>c.offset)).size,6);
assert.throws(()=>pref.clipsOf({...buf,numberOfChannels:1},6));
assert.throws(()=>pref.clipsOf({...buf,length:500},6));
assert.throws(()=>pref.clipsOf({...buf,getChannelData:()=>new Float32Array(buf.length)},6));
console.log('PASS: 300 sessions, balanced choices, conservative decisions, independent regions and invalid clips.');
// Exercise the exact packaged script with a mock UI and sound transport.
// Synthetic test signals only. No browser or microphone.
async function integration(){
  const page=fs.readFileSync(path.join(__dirname,'../AEQ-Blind-AB.html'),'utf8');
  assert.match(page, /<html lang="en">/);
  assert.doesNotMatch(page, /\p{Script=Cyrillic}/u);
  assert.match(page, /Paste tuning/);
  const icon=fs.readFileSync(path.join(__dirname,'../Mac/Assets.xcassets/AppIcon.appiconset/AEQ-32@2x.png'));
  assert.ok(page.includes(icon.toString('base64')));
  const js=page.match(/<script>([\s\S]*?)<\/script>/)[1];
  const noop=()=>{};
  const element=()=>({hidden:false,disabled:false,textContent:'',value:'',children:[],style:{},
    appendChild(n){this.children.push(n)},append(...n){this.children.push(...n)},
    replaceChildren(){this.children=[]},classList:{toggle:noop},setAttribute(k,v){this[k]=v}});
  const elements=Object.fromEntries([...page.matchAll(/ id="([^"]+)"/g)].map(m=>[m[1],element()]));
  let ctx,tick,copied,blob,stops=0;
  const events={},gains=[];
  const downloads={};
  const link=()=>({...element(),remove:noop,click(){downloads[this.download]=blob}});

  class MockAudio{
    constructor(){ctx=this;this.sampleRate=buf.sampleRate;this.currentTime=0;this.state='running'}
    addEventListener(name,fn){events[name]=fn}
    async resume(){}
    async decodeAudioData(){return buf}
    createGain(){
      const gain={setValueAtTime:noop,setTargetAtTime:noop,cancelScheduledValues:noop,linearRampToValueAtTime(v){this.value=v}};
      gains.push(gain);
      return {connect:noop,disconnect:noop,gain};
    }
    createBuffer(ch,len,rate){assert.equal(ch,2);assert.equal(len,rate*10);return{copyToChannel:noop}}
    createBufferSource(){return {connect:noop,disconnect:noop,start:noop,stop(){stops++}}}
  }
  const context=vm.createContext({document:{body:element(),getElementById:k=>elements[k],createElement:tag=>tag==="a"?link():element(),addEventListener:noop},
    crypto,Uint32Array,Blob,URL:{createObjectURL:b=>{blob=b;return "blob:test"},revokeObjectURL:noop},AudioContext:MockAudio,setInterval:cb=>{tick=cb},setTimeout:f=>f(),atob,
    navigator:{mediaDevices:{addEventListener:(name,fn)=>events[name]=fn},clipboard:{writeText:async t=>{copied=t}}},Float32Array});
  new vm.Script(js.replace('const pair=session.current,c=', 'globalThis.pair=session.current;const pair=session.current,c=')).runInContext(context);
  const el=elements;
  el.volume.value=-12;el.device.value='Test headset';el.base.value='flat';
  el.files.files=[{name:'example.wav',arrayBuffer:async()=>new ArrayBuffer(16)}];el.files.onchange();
  await el.begin.onclick();
  assert.equal(el.errors.textContent,'');
  assert.equal(el.trial.hidden,false);
  assert.equal(el.track.textContent,'Clip 1');
  assert.equal(el.round.textContent,'1 of 18');
  assert.equal(el.phase.textContent,'Find your sound');
  for(let i=0;i<21;i++){
    assert.ok(el.tie.disabled);
    if(!i){
      await el.hearA.onclick();
      assert.equal(gains[0].value,10**(-12/20));
      el.volume.value=4;el.volume.oninput();assert.equal(gains[0].value,1);
      ctx.currentTime+=2;tick();
      await el.hearB.onclick();
      ctx.currentTime+=2;tick();
      assert.equal(el.tie.disabled,false);
      events.sinkchange();assert.equal(stops,2);
      assert(el.tie.disabled&&el.copy.disabled&&el.export.disabled&&el.hearA.disabled);
      el.resumeRoute.onclick();
      assert(el.preferA.disabled&&el.preferB.disabled&&el.tie.disabled);
      assert.deepEqual([el.stateA.textContent,el.stateB.textContent],['Listen','Listen']);
      assert.equal(el.position.textContent,'0.0 s');
      await el.hearA.onclick();
    }
    ctx.currentTime+=2;tick();
    assert.ok(el.tie.disabled);
    await el.hearB.onclick();
    ctx.currentTime+=2;tick();
    assert.equal(el.tie.disabled,false);
    const t=context.pair;
    if(t.stage==='combined'||t.key==='space'){
      const key=t.key||'space';
      el[t.a[key]>t.b[key]?'preferA':'preferB'].onclick();
    }else el.tie.onclick();
  }
  assert.equal(el.result.hidden,false);
  assert.equal(el.errors.textContent,'');
  assert.equal(el.copy.textContent,'Copy profile');
  await el.copy.onclick();
  assert.equal(el.copy.textContent,'Copied');
  el.export.onclick();el.log.onclick();
  assert.equal(await downloads['AEQ-Tone.json'].text(),copied+'\n');
  const report=JSON.parse(await downloads['AEQ-Session.json'].text());
  assert.deepEqual(report.profile,JSON.parse(copied));
  assert.equal(report.history.length,21);
  assert.ok(!JSON.stringify(report).includes('example'));
  assert.deepEqual(JSON.parse(copied),{preset:'flat',bass:0,presence:0,air:0,width:1,crossfeed:0,space:1,boost:0});
  await el.quiet.onclick();assert.equal(gains.at(-1).value,10**(-18/20));
  el.comfort.value=1;el.comfort.oninput();assert.equal(gains.at(-1).value,1);
  events.devicechange();assert.equal(el.audition.textContent,'');assert(el.export.disabled);
  el.resumeRoute.onclick();assert(!el.export.disabled);
  el.boost.value=.35;el.boost.oninput();el.export.onclick();
  const manual=await downloads['AEQ-Tone.json'].text();
  assert.deepEqual(JSON.parse(manual),{...report.profile,boost:.35});
  if(process.argv[2])fs.writeFileSync(process.argv[2],manual);
  console.log('PASS: packaged script, mock audio transport, listened-both gate, vote, completion and eight-key export.');
}
integration().catch(e=>{console.error(e);process.exitCode=1});

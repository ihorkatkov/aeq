'use strict';
const fs = require('node:fs'), vm = require('node:vm'), assert = require('node:assert/strict');
const page=fs.readFileSync('AEQ-Listening-Lab.html','utf8');
const parts=[...page.matchAll(/<script[^>]*>([\s\S]*?)<\/script>/g)].map(m=>m[1]);
assert.equal(parts.length,3);
for(const js of parts)new vm.Script(js);
const kernel=new WebAssembly.Module(Buffer.from(page.match(/atob\('([a-zA-Z0-9+/=]+)'\)/)[1],'base64'));
assert.equal(WebAssembly.Module.imports(kernel).length,0);
const e=new WebAssembly.Instance(kernel,{}).exports;
e._initialize();
assert.ok(Math.abs(e.pa_trim_db(48000,1,0,0,0)+4.5)<1e-8);
assert.ok(e.pa_response(44100,2,0,0,0,55)>e.pa_response(44100,1,0,0,0,55)+2.95);
const ref=fs.readFileSync(process.argv[2]);
let pos=0,delta=0;
for(const sampleRate of [44100,48000]){
  let Worklet;
  class Host {constructor(){this.port={postMessage(peak){assert.ok(peak>=0&&peak<=1)}}}}
  vm.runInNewContext(parts[0]+parts[1],{sampleRate,AudioWorkletProcessor:Host,
    registerProcessor:(id,ctor)=>{assert.equal(id,'aeq-render');Worklet=ctor}});
  let tone={preset:1,bass:0,presence:0,air:0,width:1,crossfeed:0,dry:false};
  const render=new Worklet({processorOptions:{module:kernel,tone}});
  let seed=59;
  for(let n=0;n<128;n++){
    if(n===37)tone={preset:2,bass:2,presence:-1,air:.5,width:1.12,crossfeed:.17,dry:false};
    if(n===65)tone.dry=true;
    if(n===88)tone={preset:0,bass:0,presence:0,air:0,width:1,crossfeed:0,dry:false};
    if(n===100)tone={...tone,preset:3,bass:2,width:1.15,crossfeed:.25,space:.75,boost:.5};
    if(n===115)tone={preset:4,bass:0,presence:0,air:0,width:1,crossfeed:0,space:1,boost:1,dry:false};
    if([37,65,88,100,115].includes(n))render.port.onmessage({data:tone});
    let src=[new Float32Array(128),new Float32Array(128)],out=src.map(a=>a.slice());
    for(let i=0;i<256;i++){
      seed=(Math.imul(seed,1664525)+1013904223)>>>0;
      src[i%2][i>>1]=n?((seed>>>16)-32768)/65536:(i===0?.9:0);
    }
    assert.ok(render.process([src],[out]));
    for(let i=0;i<256;i++,pos+=4)delta=Math.max(delta,Math.abs(out[i%2][i>>1]-ref.readFloatLE(pos)));
  }
}
const fx=e.pa_create(48000),address=e.malloc(8192*4);
assert(fx && address);
e.pa_effects(fx,0,0,0,0,1,0,1,1);
const pulse=new Float32Array(e.memory.buffer,address,8192);
pulse.fill(0);pulse[0]=.05;
e.pa_process(fx,address,4096);
for(const value of pulse){delta=Math.max(delta,Math.abs(value-ref.readFloatLE(pos)));pos+=4}
e.free(address);e.pa_destroy(fx);
assert.equal(pos,ref.length);
assert.ok(delta<1e-6,'PCM mismatch '+delta);
console.log('Native ↔ packaged WASM, '+pos/4+' samples, max absolute difference '+delta);

// Unit-test the standalone controller with an isolated fake transport and
// simple view stubs. No browser, device access or user media needed.
async function testController(){
  const noop=()=>{};
  const make=()=>({setAttribute(k,v){this[k]=v},classList:{toggle:noop},style:{},nextElementSibling:{}});
  const elements=Object.fromEntries([...page.matchAll(/ id="([^"]+)"/g)].map(m=>[m[1],make()]));
  const presets=Array.from({length:5},make);
  const graph=elements.graph;
  graph.clientWidth=560;graph.clientHeight=170;
  graph.getContext=()=>new Proxy({createLinearGradient:()=>({addColorStop:noop})},{get:(target,k)=>target[k]||noop});
  const stub={getElementById:key=>elements[key],querySelectorAll:()=>presets};
  let processor,context,player,copied;
  class MockContext {
    constructor(){this.sampleRate=48000;this.currentTime=0;context=this}
    resume(){}
    createScriptProcessor(){processor={connect:noop};return processor}
    createBufferSource(){player={start:noop,stop:noop,disconnect:noop,connect:noop};return player}
    async decodeAudioData(){return {length:48000*15,duration:15,numberOfChannels:2}}
  }
  const scope=vm.createContext({document:stub,window:{addEventListener:noop},setInterval:noop,atob,
    AudioContext:MockContext,navigator:{clipboard:{writeText:async text=>{copied=text}}}});
  vm.runInContext(parts[0]+parts[2],scope);
  assert.match(elements.trim.textContent,/-4.5 dB/);
  presets[2].onclick();assert.equal(presets[2]['aria-pressed'],'true');
  await vm.runInContext("load({name:'fixture.wav',arrayBuffer:async()=>new ArrayBuffer(8)})",scope);
  assert.equal(elements.play.disabled,false);
  await elements.play.onclick();
  context.currentTime=1.5;elements.loop.onclick();
  assert.ok(player.loop);assert.equal(player.loopStart,1.5);assert.equal(player.loopEnd,11.5);
  elements.dry.onclick();assert.match(elements.trim.textContent,/Original/);
  elements.air.oninput({target:{value:'0.75'}});await elements.copy.onclick();
  if(process.argv[3]){
    const {space,boost,...legacy}=JSON.parse(copied);
    fs.writeFileSync(process.argv[3],JSON.stringify(legacy));
  }
  assert.deepEqual(JSON.parse(copied),{preset:'deep',bass:0,presence:0,air:.75,width:1,crossfeed:0,space:0,boost:0});
  presets[4].onclick();
  elements.space.oninput({target:{value:'.5'}});
  elements.boost.oninput({target:{value:'.25'}});
  await elements.copy.onclick();
  assert.deepEqual(JSON.parse(copied),{preset:'sony',bass:0,presence:0,air:0,width:1,crossfeed:0,space:.5,boost:.25});
  assert.equal(elements.wet['aria-pressed'],'true');
  const getChannelData=()=>new Float32Array(2048);
  processor.onaudioprocess({inputBuffer:{getChannelData},outputBuffer:{getChannelData}});
  elements.seek.oninput({target:{value:'9'}});assert.ok(!player.loop);
  await elements.play.onclick();assert.equal(elements.play['aria-label'],'Play');
  assert.equal(elements.warning.textContent,'');
  console.log('Lab controller OK: fallback stream, playback, loop, seek, A/B and copy tuning (mock host).');
}
testController().catch(e=>{console.error(e);process.exitCode=1});

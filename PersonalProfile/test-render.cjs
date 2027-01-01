'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const PairRenderer = require('./render.js');
const html = fs.readFileSync(path.join(__dirname, '../AEQ-Listening-Lab.html'), 'utf8');
const encoded = html.match(/atob\('([A-Za-z0-9+/=]+)'\)/);
assert(encoded, 'Listening Lab must contain a WASM module');
const blind = fs.readFileSync(path.join(__dirname, '../AEQ-Blind-AB.html'), 'utf8');
assert.equal(blind.match(/const aeqWasm='([^']+)'/)[1], encoded[1], 'Both labs must use identical DSP bytes');
const wasm = new WebAssembly.Module(Buffer.from(encoded[1], 'base64'));
const renderer = new PairRenderer(wasm);
const flat = {preset:'flat', bass:0, presence:0, air:0, width:1, crossfeed:0};
const deep = {...flat, preset:'deep', air:1, width:1.1, crossfeed:0.25};
const clarity = {...flat, preset:'clarity', presence:-0.75, bass:1.25};

function rms([left, right]) {
  let total = 0;
  for (let i = 0; i < left.length; i++) total += left[i]**2 + right[i]**2;
  return Math.sqrt(total / (2 * left.length));
}

function check(result, n) {
  const {a, b, trimA, trimB} = result;
  assert.equal(Math.max(trimA, trimB), 0);
  assert(Number.isFinite(trimA) && Number.isFinite(trimB));
  assert(Math.abs(20 * Math.log10(rms(a) / rms(b))) < 0.00001);
  for (const samples of [...a, ...b]) {
    assert(samples instanceof Float32Array);
    assert.equal(samples.length, n);
    assert(samples[0] === 0 && samples[n-1] === 0);
    for (const sample of samples) assert(Math.abs(sample) <= 1);
  }
}

// Synthetic test signals only. Asymmetric channel content detects stereo swaps.
for (const rate of [8000, 44100, 48000, 96000]) {
  const n = rate === 8000 ? rate * 12 : rate * 3 + 137;
  const left = Float32Array.from({length:n}, (_, i) => 0.4 * Math.cos(i * 0.042));
  const right = Float32Array.from({length:n}, (_, i) => 0.1 * Math.sin(i * 0.177));
  const before = [left.slice(), right.slice()];
  const pair = (a,b) => renderer.pair(left, right, rate, a, b);
  const same = pair(flat, flat);
  check(same, n);
  assert.deepEqual(same.a, same.b);
  for (let channel = 0; channel < 2; channel++) {
    const fade = Math.round(rate * 0.01);
    assert.deepEqual(same.a[channel].subarray(fade, n-fade), before[channel].subarray(fade, n-fade));
    assert.notEqual(same.a[channel].buffer, same.b[channel].buffer);
  }
  const effects = {...flat,space:1,boost:1};
  const pulse = new Float32Array(n);
  pulse[4095]=pulse[n-Math.ceil(rate*.015)]=.03;
  const aligned = renderer.pair(pulse,new Float32Array(n),rate,flat,{...flat,boost:1});
  assert.equal(aligned.equivalent,true);
  const eq = renderer.pair(pulse,new Float32Array(n),rate,flat,{...flat,bass:4});
  assert.deepEqual(eq.metrics.delayFrames,[0,32]);
  assert.deepEqual(pair({...flat,air:1},deep).metrics.delayFrames,[rate===8000?0:32,32]);
  for(const i of [4095,n-Math.ceil(rate*.015)]) {
    assert(eq.b[0][i]>0 && eq.b[0][i-1]===0);
  }
  for(const i of [4095,n-Math.ceil(rate*.015)]) {
    assert(aligned.a[0][i]>0);
    assert(aligned.b[0][i]>0);
    assert(Math.abs(aligned.b[0][i-1])<1e-7);
  }
  const comparison = pair(flat,effects);
  check(comparison,n);
  assert.equal(comparison.equivalent,false);
  assert.notDeepEqual(comparison.a,comparison.b);
  const inverse = pair(effects,flat);
  assert.deepEqual(comparison.a,inverse.b);
  assert.deepEqual(comparison.b,inverse.a);
  check(pair({...flat,preset:"airpods",space:.5},{...flat,preset:"sony",boost:.5}),n);
  const both = pair(clarity, deep);
  check(both, n);
  assert.notEqual(both.trimA, both.trimB);
  const swapped = pair(deep, clarity);
  assert.deepEqual(swapped.a, both.b);
  assert.deepEqual(swapped.b, both.a);
  assert.equal(swapped.trimA, both.trimB);
  assert.equal(swapped.trimB, both.trimA);
  const raw = pair(clarity, clarity);
  assert(Math.abs(20*Math.log10(rms(both.a)/rms(raw.a)) - both.trimA) < 0.00001);
  assert.deepEqual([left,right], before);
}

const signal = new Float32Array(24000);
signal[4095] = 0.6;
signal[4096] = -0.75;
signal[23800] = 0.8;
const silent = new Float32Array(signal.length);
const render = (a=signal, b=silent, rate=8000, tone=flat) => renderer.pair(a,b,rate,flat,tone);
assert.deepEqual(render().a, [signal,silent]);
assert.throws(() => render(silent, silent), /silent/);
assert.throws(() => render(signal, silent.subarray(1)), /equal/);
assert.throws(() => render([], []), RangeError);
assert.throws(() => render(signal, silent, 48000), RangeError);
const long = new Float32Array(96001);
assert.throws(() => render(long,long), RangeError);
for (const rate of [NaN, -100, Infinity, '8000', 7999, 384001]) {
  assert.throws(() => render(signal,silent,rate), RangeError);
}
for (const value of [Infinity, NaN, -17]) {
  const bad = signal.slice();
  bad[1000] = value;
  assert.throws(() => render(bad), /sample/);
}
for (const bad of [{preset: 'custom'}, {bass:7}, {air:NaN}, {space:1.1}, {boost:-.01}, {boost:null}, {width:0}, {crossfeed:true}, {presence:'0'}]) {
  assert.throws(() => render(signal,silent,8000,{...flat,...bad}), RangeError);
}
// Reusing the instance should reach a stable heap even after failed renders.
const heap = renderer.engine.memory.buffer.byteLength;
for (let i = 0; i < 80; i++) {
  assert.throws(() => render(silent,silent), /silent/);
  assert.deepEqual(render(signal, silent, 8000, deep).b, render(signal, silent, 8000, deep).b);
}
assert.equal(renderer.engine.memory.buffer.byteLength, heap);
console.log('PairRenderer passed stereo, RMS, duration, invalid input, symmetry and WASM heap checks.');

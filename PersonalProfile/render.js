// Offline, sample-aligned comparisons using the Listening Lab DSP.
const PairRenderer = (() => {
  'use strict';
  const FRAMES = 4096;
  const presets = ['flat', 'clarity', 'deep','airpods','sony'];
  const ranges = {bass: [-6, 6], presence: [-6, 6], air: [-6, 6],
                  width: [0.5, 1.5], crossfeed: [0, 1], space:[0,1], boost:[0,1]};

  function settings(tone) {
    const index = presets.indexOf(tone && tone.preset);
    if (index < 0) throw new RangeError('Choose a supported headphone preset.');
    const values = [index];
    for (const [name, [lo, hi]] of Object.entries(ranges)) {
      const value = (name==='space'||name==='boost') && !(name in tone) ? 0 : tone[name];
      if (!Number.isFinite(value) || value < lo || value > hi)
        throw new RangeError('Invalid setting for ' + name + '.');
      values.push(value);
    }
    return values;
  }

  function render(e, addr, left, right, rate, config, verify) {
    const n = left.length;
    const l = new Float32Array(n), r = new Float32Array(n);
    const fade = Math.round(rate * 0.01);
    const dsp = e.pa_create(rate);
    if (!dsp) throw new Error('Cannot create the AEQ engine.');
    // Match make_plan: a shelf above the filter cutoff is skipped.
    const [preset,bass,presence,air,width,crossfeed,space,boost] = config;
    const processed = preset || bass || presence || (air && 10000 < .495*rate) ||
                      width !== 1 || crossfeed || space || boost;
    const delay = processed ? e.pa_effect_delay(rate) : 0;
    try {
      e.pa_effects(dsp, ...config);

      // Make the view after allocations in case the WASM heap grew.
      const block = new Float32Array(e.memory.buffer, addr, 2 * FRAMES);
      for (let offset = 0; offset < n+delay; offset += FRAMES) {
        const size = Math.min(FRAMES, n+delay - offset);
        for (let j = 0; j < size; j++) {
          block[2*j] = left[offset+j] ?? 0;
          block[2*j+1] = right[offset+j] ?? 0;
        }
        e.pa_process(dsp, addr, size);
        for (let j = 0; j < size; j++) {
          const i = offset+j-delay;
          if(i<0)continue;
          l[i] = block[2*j];
          r[i] = block[2*j+1];
        }
      }
    } finally {
      e.pa_destroy(dsp);
    }
    const raw=measure([l,r],verify);
    // Record the unmodified DSP output before the two identical 10 ms fades.
    for(let i=0;i<fade;i++){
      const t=i/fade,gain=t*t*(3-2*t);
      for(const j of [i,n-1-i]){l[j]*=gain;r[j]*=gain}
    }
    const rms = measure([l,r],false).rms;
    if (!Number.isFinite(rms) || rms < 1e-6)
      throw new RangeError('This clip is silent or too quiet. Select another passage.');
    return {channels:[l,r],raw,delay};
  }

  // BS.1770 stereo K weighting at the session's fixed 48 kHz rate.
  // Partition into 100 ms hops, then gate overlapping 400 ms windows.
  function integrated(channels) {
    const hops=new Float64Array(Math.floor(channels[0].length/4800));
    for(const samples of channels){
      let x1=0,x2=0,y1=0,y2=0,z1=0,z2=0;
      for(let i=0;i<hops.length*4800;i++){
        const x=samples[i];
        const y=1.53512485958697*x-2.69169618940638*x1+1.19839281085285*x2
          +1.69065929318241*y1-.73248077421585*y2;
        const z=y-2*y1+y2+1.99004745483398*z1-.99007225036621*z2;
        x2=x1;x1=x;y2=y1;y1=y;z2=z1;z1=z;
        hops[Math.floor(i/4800)]+=z*z;
      }
    }
    const blocks=[];
    for(let i=3;i<hops.length;i++){
      const e=(hops[i]+hops[i-1]+hops[i-2]+hops[i-3])/19200;
      if(e>10**((-70+.691)/10))blocks.push(e);
    }
    if(!blocks.length)throw Error('No measurable loudness above the absolute gate.');
    const mean=a=>a.reduce((x,y)=>x+y,0)/a.length;
    const relative=mean(blocks)/10;
    return -.691+10*Math.log10(mean(blocks.filter(e=>e>relative)));
  }

  // Fourfold reconstruction including original samples and zero-padded boundaries.
  const phases=[.25,.5,.75].map(f=>Float64Array.from({length:32},(_,j)=>{
    const x=Math.PI*(j-15-f);
    return Math.sin(x)/x*(.42+.5*Math.cos(x/16)+.08*Math.cos(x/8));
  }));
  function measure(channels,verify){
    let sample=0,peak=0,sum=0;
    for(const x of channels){
      for(const v of x){sample=Math.max(sample,Math.abs(v));sum+=v*v}
      if(!verify)continue;
      const pad=new Float32Array(x.length+62);
      pad.set(x,31);
      for(const coeff of phases)for(let i=0;i<=pad.length-32;i++){
        let v=0;
        for(let j=0;j<32;j++)v+=pad[i+j]*coeff[j];
        peak=Math.max(peak,Math.abs(v));
      }
    }
    const m={rms:Math.sqrt(sum/(2*channels[0].length)),samplePeak:sample};
    if(verify){
      m.lufs=integrated(channels);
      m.dbTP=20*Math.log10(Math.max(peak,sample));
    }
    if(!Object.values(m).every(Number.isFinite))throw Error('Indeterminate signal measurement.');
    return m;
  }
  function match(a,b,verify){
    const pre=[a,b].map(s=>measure(s.channels,verify));
    const level=m=>verify?m.lufs:20*Math.log10(m.rms);
    const target=Math.min(...pre.map(level));
    const trims=pre.map(m=>target-level(m));
    const sharedDb=verify?Math.min(0,-1.5-Math.max(...pre.map((m,i)=>m.dbTP+trims[i]))):0;
    const post=[a,b].map((s,i)=>{
      const gain=10**((trims[i]+sharedDb)/20);
      for(const channel of s.channels)for(let j=0;j<channel.length;j++)channel[j]*=gain;
      return measure(s.channels,verify);
    });
    if(verify&&(Math.abs(post[0].lufs-post[1].lufs)>.2||post.some(m=>m.dbTP> -1)))
      throw Error('Verification stopped. Loudness or true peak outside limits.');
    return {raw:[a.raw,b.raw],delayFrames:[a.delay,b.delay],pre,post,trims,sharedDb};
  }

  return class PairRenderer {
    static parseTone(text){
      const tone=JSON.parse(text);
      const legacy=['preset','bass','presence','air','width','crossfeed'];
      const full=[...legacy,'space','boost'];
      if(!tone||![legacy,full].some(fields=>fields.length===Object.keys(tone).length&&
        fields.every(k=>Object.hasOwn(tone,k))))throw Error('Paste a six- or eight-field Tone.');
      settings(tone);
      return {space:0,boost:0,...tone};
    }

    constructor(module) {
      this.engine = new WebAssembly.Instance(module, {}).exports;
      this.engine._initialize();
    }

    pair(left, right, rate, toneA, toneB, verify=false) {
      if(verify&&rate!==48000)throw Error('Verification requires 48 kHz.');
      if (!Number.isFinite(rate) || rate < 8000 || rate > 384000)
        throw new RangeError('Expected a sample rate from 8 to 384 kHz.');
      if (!(left instanceof Float32Array) || !(right instanceof Float32Array)
          || left.length !== right.length || left.length < rate*3 || left.length > rate*12)
        throw new RangeError('Supply two equal 3–12 second Float32 channels.');
      const configA = settings(toneA), configB = settings(toneB);
      for (let i = 0; i < left.length; i++) {
        if (!(Math.abs(left[i]) <= 16 && Math.abs(right[i]) <= 16))
          throw new RangeError('Invalid audio sample.');
      }
      const e = this.engine;
      const addr = e.malloc(2 * FRAMES * Float32Array.BYTES_PER_ELEMENT);
      if (!addr) throw new Error('Cannot allocate a stereo render block.');
      try {
        const a = render(e, addr, left, right, rate, configA, verify);
        const b = render(e, addr, left, right, rate, configB, verify);
        const metrics=match(a,b,verify);
        metrics.input=measure([left,right],verify);
        const [trimA,trimB]=metrics.trims.map(db=>db+metrics.sharedDb);
        const target=Math.min(...metrics.post.map(m=>m.rms));
        // With no limiting, pure Boost disappears after level matching.
        // Count indistinguishable pairs as ties, even if a side is chosen.
        let error=0;
        for(let c=0;c<2;c++) for(let i=0;i<left.length;i++)
          error+=(a.channels[c][i]-b.channels[c][i])**2;
        const equivalent=error<=2*left.length*target*target*1e-8;
        return {a:a.channels,b:b.channels,trimA,trimB,equivalent,metrics};
      } finally {
        e.free(addr);
      }
    }
  };
})();

if (typeof module !== 'undefined' && module.exports) module.exports = PairRenderer;

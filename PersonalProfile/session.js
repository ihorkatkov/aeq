'use strict';
// A single-listener preference experiment, not an ABX discrimination test.
const Preferences = (() => {
  const values = {bass:[-1.5,0,1.5],presence:[-1.5,0,1.5],air:[-1.5,0,1.5],
                  width:[.85,1,1.15],crossfeed:[0,.2,.4],space:[0,.5,1]};
  const keys=Object.keys(values);
  const tuningRounds=keys.length*3;
  const same=(a,b)=>a.preset===b.preset && a.boost===b.boost && keys.every(k=>a[k]===b[k]);
  function shuffled(list,rand){
    for(let i=list.length-1;i>0;--i){
      const j=Math.floor(rand()*(i+1));
      [list[i],list[j]]=[list[j],list[i]];
    }
    return list;
  }
  function newSession(input,rand=Math.random){
    const preset=typeof input==='string'?input:input.preset;
    if(!['flat','clarity','deep','airpods','sony'].includes(preset))throw Error('Unknown preset');
    const base=Object.freeze({preset,bass:0,presence:0,air:0,width:1,crossfeed:0,space:0,boost:0,...(typeof input==="string"?{}:input)});
    const schedule=[],history=[];
    const blocks=[[],[],[]];
    let proposal=null;
    for(const key of keys){
      // Each value appears on A and on B exactly once. Picking a side
      // throughout the block therefore cannot produce a winner.
      const [x,y,z]=shuffled([0,1,2],rand);
      const pairs=shuffled([[x,y],[y,z],[z,x]],rand);
      for(let b=0;b<3;b++){
        const [i,j]=pairs[b];
        blocks[b].push({stage:'single',key,clip:b,
          a:{...base,[key]:values[key][i]},b:{...base,[key]:values[key][j]}});
      }
    }
    for(const b of blocks)schedule.push(...shuffled(b,rand));
    function estimate(){
      const result={...base};
      for(const k of keys){
        const wins=values[k].map(v=>history.filter(h=>h.key===k && h.vote!=='tie' && h[h.vote][k]===v).length);
        const winner=wins.indexOf(2);
        if(winner>=0)result[k]=values[k][winner];
      }
      return result;
    }
    function answer(raw,equivalent=false){
      const vote=equivalent?'tie':raw;
      const pair=schedule[history.length];
      if(!pair || !['a','b','tie'].includes(vote))throw Error('Invalid vote');
      history.push({...pair,vote,raw,reason:equivalent?'equivalent':raw==='tie'?'no_preference':null});
      if(history.length===tuningRounds){
        proposal=Object.freeze(estimate());
        if(!same(proposal,base)){
          // Put the candidate on each side at least once.
          const positions=shuffled([true,false,rand()<.5],rand);
          positions.forEach((left,i)=>schedule.push({stage:'combined',clip:3+i,
            a:left?proposal:base,b:left?base:proposal}));
        }
      }
    }
    function report(){
      if(history.length!==schedule.length)throw Error('Session is incomplete');
      const final=history.filter(h=>h.stage==='combined');
      const wins=final.filter(h=>h.vote!=='tie' && same(h[h.vote],proposal)).length;
      const ties=final.filter(h=>h.vote==='tie').length;
      return {format:'aeq.preference.v2',base,proposal,proposedWins:wins,baselineWins:final.length-wins-ties,
        finalTies:ties,suggested:wins>=2,profile:wins>=2?proposal:base,history:history.slice()};
    }
    return {get current(){return schedule[history.length]},get index(){return history.length},answer,report};
  }
  // Divide each file into regions. Keep only the best non-silent ten-second
  // window from each region. Odd-numbered regions are for quick preview.
  function clipsOf(buffer,count){
    const sr=buffer.sampleRate,n=Math.round(sr*10);
    if(buffer.numberOfChannels!==2)throw Error('Choose a stereo file with two channels.');
    if(buffer.length<n*count)throw Error('Track too short. Use one track of 60 seconds, two of 40 seconds each, or three of 20 seconds each.');
    const l=buffer.getChannelData(0),r=buffer.getChannelData(1);
    const out=[];
    const step=Math.max(1,Math.floor(sr*.5));
    for(let j=0;j<count;j++){
      const lo=Math.floor(buffer.length*j/count),end=Math.floor(buffer.length*(j+1)/count);
      let best=-1,from=lo;
      for(let pos=lo;pos<=end-n;pos+=step){
        let e=0;
        for(let i=pos;i<pos+n;i+=31)e+=l[i]*l[i]+r[i]*r[i];
        if(e>best){best=e;from=pos}
      }
      if(!(best>1e-7*2*n/31)) throw Error('Part of this track is too quiet. Try another stereo recording.');
      out.push({left:l.slice(from,from+n),right:r.slice(from,from+n),offset:from/sr});
    }
    return out;
  }
  function score(raw,side,equivalent){
    if(!['a','b','tie'].includes(raw)||!['a','b'].includes(side)||typeof equivalent!=='boolean')
      throw Error('Invalid comparison.');
    const reason=equivalent?'equivalent':raw==='tie'?'no_preference':null;
    return {raw,counted:reason?'tie':raw===side?'candidate':'base',reason};
  }
  function decide(rows){
    const count=k=>rows.filter(r=>r.counted===k).length;
    const wins=count('candidate'),losses=count('base');
    const ties=rows.filter(r=>r.reason==='no_preference').length;
    const equivalent=rows.filter(r=>r.reason==='equivalent').length;
    const complete=rows.length===12&&rows.every(r=>{
      if(!['a','b'].includes(r.side)||!['a','b','tie'].includes(r.raw))return false;
      const expected=score(r.raw,r.side,r.reason==='equivalent');
      return expected.counted===r.counted&&expected.reason===r.reason;
    });
    return {wins,losses,ties,equivalent,complete,confirmed:complete&&wins>=10};
  }
  // Hash both decoded channels locally. Never serialize content fingerprints.
  async function fingerprint(left,right){
    const bits=new Float32Array(2*left.length);
    bits.set(left);bits.set(right,left.length);
    return Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bits))).join('.');
  }
  async function register(buffer,seen){
    if(buffer.numberOfChannels!==2)throw Error('Use stereo recordings.');
    const id=await fingerprint(buffer.getChannelData(0),buffer.getChannelData(1));
    if(seen.has(id))throw Error('Duplicate decoded recording. Choose different music.');
    seen.add(id);
  }

  function sections(buffer,source){
    const n=10*buffer.sampleRate,out=[];
    const left=buffer.getChannelData(0),right=buffer.getChannelData(1);
    for(let i=0;i+n<=buffer.length;i+=n){
      const levels=[];
      for(let j=i;j<i+n;j+=buffer.sampleRate){
        let e=0;
        for(let k=j;k<j+buffer.sampleRate;k++)e+=left[k]**2+right[k]**2;
        levels.push(10*Math.log10(e/(2*buffer.sampleRate)));
      }
      if(!levels.every(x=>Number.isFinite(x)&&x> -60))continue;
      const rise=levels.slice(7).reduce((a,b)=>a+b)/3-levels.slice(0,3).reduce((a,b)=>a+b)/3;
      out.push({source,offset:i/buffer.sampleRate,left:left.subarray(i,i+n),right:right.subarray(i,i+n),
        rise,level:levels.reduce((a,b)=>a+b)/10});
    }
    return out;
  }
  function select(pool){
    function pick(kind,list){
      const used=new Set(),chosen=[];
      for(let i=0;i<4;i++){
        const c=list.find(c=>!used.has(c.source))||list[0];
        if(!c)return null;
        used.add(c.source);
        list.splice(list.indexOf(c),1);
        chosen.push({...c,kind});
      }
      return used.size>=2?chosen:null;
    }
    const builds=pick('Build',pool.filter(c=>c.rise>=6).sort((a,b)=>b.rise-a.rise));
    if(!builds)throw Error('Need four builds across multiple recordings.');
    const steady=pool.filter(c=>Math.abs(c.rise)<3).sort((a,b)=>a.level-b.level);
    // Try every feasible level split before favoring additional source diversity.
    // The groups are disjoint by construction. Each first takes distinct sources.
    for(let i=3;i<steady.length-4;i++){
      const quiet=pick('Quiet',steady.slice(0,i+1));
      if(!quiet)continue;
      const peak=pick('Peak',steady.filter(c=>c.level>=steady[i].level+3).reverse());
      if(!peak)break; // Higher splits can only shrink this upper group.
      const result=[...builds,...quiet,...peak];
      if(new Set(result.map(c=>c.source)).size>=3)return result;
    }
    throw Error('Need four quiet and four loud clips with 3 dB contrast, from at least three recordings overall.');
  }
  function verification(base,proposal,clips,rand=Math.random){
    if(same(base,proposal)||clips.length!==12||base.boost!==proposal.boost)
      throw Error('No valid comparison.');
    const schedule=shuffled(clips.map((c,clip)=>{
      const side=rand()<.5?'a':'b';
      return Object.freeze({stage:'verify',clip,side,a:side==='a'?proposal:base,b:side==='b'?proposal:base});
    }),rand);
    const rows=[];
    function answer(raw,equivalent){
      const pair=schedule[rows.length];
      rows.push({...pair,...score(raw,pair.side,equivalent)});
    }
    let result;
    function report(){
      if(rows.length!==12)throw Error('Incomplete verification.');
      return result??={schedule,history:rows,decision:decide(rows)};
    }
    return {partial:()=>({schedule,history:rows}),get current(){return schedule[rows.length]},get index(){return rows.length},answer,report};
  }
  return {fingerprint,register,verification,score,decide,select,sections,newSession,clipsOf,keys,same,tuningRounds};
})();
if(typeof module!=='undefined')module.exports=Preferences;

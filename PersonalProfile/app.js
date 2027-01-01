(() => {
  const $=id=>document.getElementById(id);
  const pages=['setup','trial','result'],votes=['preferA','preferB','tie'];
  const labels={bass:'Bass',presence:'Presence',air:'Air',width:'Stereo width',crossfeed:'Crossfeed',space:'Space',boost:'Boost'};
  let audio,renderer,session,clips=[],rendered,nodes=null,started=0,position=0,side='a';
  let heard={a:0,b:0},since=0,report,exposures=[],toneText,device,opening=false;
  const minTime=1.5;
  function show(page){for(const id of pages)$(id).hidden=id!==page;$('errors').textContent=''}
  function notice(msg){$('errors').textContent=msg}
  function failure(err){stop(false);notice(err.message||'Could not open this audio. Try a WAV or MP3 file.')}
  function download(name,text){
    const link=document.createElement('a'),url=URL.createObjectURL(new Blob([text+'\n'],{type:'application/json'}));
    link.download=name;link.href=url;document.body.appendChild(link);
    link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),2000);
  }
  $('pick').onclick=()=>$('files').click();
  $('files').onchange=()=>{
    const names=Array.from($('files').files,f=>f.name);
    $('selection').textContent=names.join(' · ')||'Choose up to three stereo files.';
    $('begin').disabled=!names.length||names.length>3;
    notice(names.length>3?'Choose no more than three tracks.':'');
  };
  function lock(flag){
    for(const id of ['pick','base','device','begin','held','saved','files'])$(id).disabled=flag;
    if(!flag)$('begin').textContent='Start blind test';
  }
  let interruptions=[],hold=[],unavailable='',paused=false,comfortClips={},audition,selected;
  const random=()=>crypto.getRandomValues(new Uint32Array(1))[0]/4294967296;
  function startingTone(){
    const text=$('saved').value.trim();
    if(!text)return $('base').value;
    return PairRenderer.parseTone(text);
  }
  async function decode(file,seen){
    const buffer=await audio.decodeAudioData(await file.arrayBuffer());
    await Preferences.register(buffer,seen);
    return buffer;
  }
  function stopComfort(){
    if(audition){audition.src.stop();audition.bus.disconnect();audition=null}
    $('audition').textContent='';
  }
  function setPaused(flag){
    paused=flag;
    $('resumeRoute').hidden=!flag;
    for(const id of ['copy','export','verify','hearA','hearB','transport','quiet','build','peak'])$(id).disabled=flag;
  }
  function pauseRoute(){
    if(!device)return;
    setPaused(true);stop(false);stopComfort();
    if(!$('trial').hidden){
      interruptions.push({stage:session.current.stage,index:session.index});
      heard={a:0,b:0};position=0;paint();
    }
    $('resumeRoute').textContent='I am back on '+device;
    notice('Output may have changed. Reconnect the original headphones or start over.');
  }
  navigator.mediaDevices?.addEventListener('devicechange',pauseRoute);
  $('resumeRoute').onclick=()=>{
    setPaused(false);notice('');paint();
  };
  $('begin').onclick=async()=>{
    lock(true);notice('');interruptions=[];clips=[];exposures=[];hold=[];unavailable='';report=null;
    try{
      device=$('device').value.trim();
      if(!device||/^(unknown|unavailable|none)$/i.test(device))throw Error('Confirm the headphones you are wearing.');
      const base=startingTone();
      if(!renderer){
        const bytes=Uint8Array.from(atob(aeqWasm),c=>c.charCodeAt(0));
        renderer=new PairRenderer(new WebAssembly.Module(bytes));
      }
      if(!audio){
        audio=new AudioContext({sampleRate:48000});
        audio.addEventListener?.('sinkchange',pauseRoute);
      }
      await audio.resume();
      const files=Array.from($('files').files),reserved=Array.from($('held').files||[]);
      if(!files.length||files.length>3)throw Error('Choose one to three tuning tracks.');
      const train=[],check=[],seen=new Set(),sections=[];
      for(let i=0;i<files.length;i++){
        $('begin').textContent='Preparing '+(i+1)+' / '+files.length;
        const count=files.length===1?6:(files.length===2&&i===0?4:2);
        const buffer=await decode(files[i],seen);
        const source=Preferences.clipsOf(buffer,count);
        sections.push(...Preferences.sections(buffer,i));
        for(let j=0;j<source.length;j+=2){
          train.push({...source[j],source:i});
          check.push({...source[j+1],source:i});
        }
      }
      clips=train.concat(check);
      // Check the selected passages and aligned ten-second windows, not arbitrary offsets.
      const passages=new Set();
      const byLevel=sections.sort((a,b)=>a.level-b.level);
      comfortClips={quiet:byLevel[0],peak:byLevel.at(-1),build:sections.slice().sort((a,b)=>b.rise-a.rise)[0]};
      if(reserved.length>=3){
        try{
          for(const c of [...sections,...clips])passages.add(await Preferences.fingerprint(c.left,c.right));
          const pool=[];
          for(let i=0;i<reserved.length;i++){
            $('begin').textContent='Reserving '+(i+1)+' / '+reserved.length;
            try{
              const sections=Preferences.sections(await decode(reserved[i],seen),i+files.length);
              // Retain descriptors only. Re-decode selected sources once before the first vote.
              for(const {source,offset,rise,level} of sections)pool.push({source,offset,rise,level});
            }
            catch(e){throw Error('Reserved recording '+(i+1)+' · '+e.message)}
          }
          const chosen=Preferences.select(pool);
          for(const source of new Set(chosen.map(c=>c.source))){
            const file=reserved[source-files.length];
            const buffer=await audio.decodeAudioData(await file.arrayBuffer());
            for(const c of chosen.filter(c=>c.source===source)){
              const start=c.offset*audio.sampleRate,end=start+10*audio.sampleRate;
              c.left=buffer.getChannelData(0).slice(start,end);
              c.right=buffer.getChannelData(1).slice(start,end);
            }
          }
          for(const c of chosen){
            const id=await Preferences.fingerprint(c.left,c.right);
            if(passages.has(id))throw Error('Repeated passage. Use different recordings.');
            passages.add(id);
          }
          hold=chosen;
        }catch(e){unavailable=e.message}
      }else unavailable='Reserve at least three new recordings before tuning to verify.';
      if(reserved.length&&unavailable&&!confirm(unavailable+' Continue with quick preview only? Cancel to change files.'))
        throw Error(unavailable);
      $('volume').value=-12;$('volumeValue').textContent='−12 dB';
      session=Preferences.newSession(base,random);
      prepare();
      show('trial');
    }catch(err){
      device=null;setPaused(false);show('setup');
      failure(err.name==='EncodingError'? Error('Could not decode this file. Try a stereo WAV or MP3.'):err);
    }finally{lock(false)}
  };
  const bars=[];
  for(let i=0;i<48;i++){
    const item=document.createElement('i');$('wave').appendChild(item);bars.push(item)
  }
  function updateTime(){
    if(!nodes)return;
    const now=audio.currentTime;
    heard[side]+=Math.max(0,now-since);
    since=Math.max(now,since);
    position=(nodes.offset+Math.max(0,now-started))%10;
  }
  function stop(refresh=true){
    if(nodes){
      updateTime();
      const old=nodes;nodes=null;
      const now=audio.currentTime;
      for(const src of old.sources)src.stop(now+.018);
      old.bus.gain.cancelScheduledValues(now);
      old.bus.gain.setTargetAtTime(0,now,.003);
      setTimeout(()=>{old.bus.disconnect();for(const n of old.sources)n.disconnect()},80);
    }
    if(refresh)paint();
  }
  function ramp(param,target,now){
    if(typeof param.cancelAndHoldAtTime==='function')param.cancelAndHoldAtTime(now);
    else {const v=param.value;param.cancelScheduledValues(now);param.setValueAtTime(v,now)}
    param.linearRampToValueAtTime(target,now+.03);
  }
  async function hear(id){
    if(paused||opening||$('trial').hidden)return;
    opening=true;
    try{
      if(audio.state!=='running')await audio.resume();
      if(paused||$('trial').hidden)return;
      updateTime();
      if(nodes){
        if(side!==id){
          const now=audio.currentTime;
          for(const k of ['a','b'])ramp(nodes[k].gain,k===id?1:0,now);
          since=Math.max(started,now+.03);
        }
      }else{
        const group={sources:[],bus:audio.createGain(),offset:position};
        group.bus.gain.value=0;
        group.bus.connect(audio.destination);
        for(const k of ['a','b']){
          const src=audio.createBufferSource(), gain=audio.createGain();
          src.buffer=rendered[k];src.loop=true;
          gain.gain.value=k===id?1:0;
          src.connect(gain);gain.connect(group.bus);
          group[k]=gain;group.sources.push(src);
        }
        started=audio.currentTime+.035;since=started+.02;
        group.bus.gain.setValueAtTime(0,started);
        group.bus.gain.linearRampToValueAtTime(amplitude("volume"),started+.018);
        for(const src of group.sources)src.start(started,position);
        nodes=group;
      }
      side=id;paint();
    }catch(err){failure(err)}finally{opening=false}
  }
  function toggle(){if(nodes)stop();else hear(side)}
  function paint(){
    if(!session||!session.current)return;
    for(const k of ['A','B']){
      const id=k.toLowerCase(),active=!!nodes && side===id;
      $('hear'+k).setAttribute('aria-pressed',String(active));
      $('state'+k).textContent=active?'Playing':(heard[id]>=minTime?'Heard':'Listen');
    }
    $('transport').textContent=nodes?'Pause':position?'Resume':'Play';
    $('position').textContent=position.toFixed(1)+' s';
    bars.forEach((v,i)=>v.classList.toggle('on',i/48<position/10));
    const ready=!paused&&heard.a>=minTime&&heard.b>=minTime;
    for(const id of votes)$(id).disabled=!ready;
    const hint=ready?'Take your time. You can switch as often as you like.':'Listen to each side for at least 1.5 seconds to vote.';
    if($('message').textContent!==hint)$('message').textContent=hint;
  }
  function prepare(){
    const pair=session.current,c=clips[pair.clip];
    const sounds=renderer.pair(c.left,c.right,audio.sampleRate,pair.a,pair.b,pair.stage==='verify');
    rendered={metrics:sounds.metrics,trimA:sounds.trimA,trimB:sounds.trimB,equivalent:sounds.equivalent};
    for(const k of ['a','b']){
      const b=audio.createBuffer(2,c.left.length,audio.sampleRate);
      b.copyToChannel(sounds[k][0],0);b.copyToChannel(sounds[k][1],1);rendered[k]=b;
    }
    // A single, unprocessed waveform for both choices. No cue depends on which variant is playing.
    bars.forEach((bar,i)=>{
      const seg=c.left.length/bars.length;
      let e=0;
      for(let j=Math.floor(i*seg);j<(i+1)*seg;j+=37)e+=c.left[j]**2+c.right[j]**2;
      bar.style.height=(9+Math.min(31,58*Math.sqrt(e*37/seg)))+'px';
    });
    const final=pair.stage==='combined',index=session.index-(final?Preferences.tuningRounds:0),count=final?3:pair.stage==="verify"?12:Preferences.tuningRounds;
    $('phase').textContent=final?'Quick preview':pair.stage==='verify'?'Verification':'Find your sound';
    $('round').textContent=(index+1)+' of '+count;
    $('track').textContent='Clip '+(index+1);
    $('progress').replaceChildren();
    for(let i=0;i<count;i++){
      const segment=document.createElement('i');
      segment.className=i<index?'done':i===index?'now':'';
      $('progress').appendChild(segment);
    }
    side='a';position=0;heard={a:0,b:0};
    paint();
  }
  function vote(choice){
    if(paused||opening||!session.current||heard.a<minTime||heard.b<minTime)return;
    const playing=!!nodes;
    stop(false);
    exposures.push({metrics:rendered.metrics,secondsA:+heard.a.toFixed(2),secondsB:+heard.b.toFixed(2),
                    equivalent:rendered.equivalent,attenuationA_dB:rendered.trimA,attenuationB_dB:rendered.trimB});
    session.answer(choice,rendered.equivalent);
    try{
      if(!session.current){finish();return}
      prepare();
      if(playing)hear('a');
    }catch(err){invalid(err)}
  }
  function select(profile){
    stopComfort();
    selected=profile;
    $('boost').value=profile.boost;
    $('comfort').value=-18;
    $('comfortValue').textContent='−18 dB';
    updateExport(profile.boost);
  }
  function updateExport(boost){
    stopComfort();
    toneText=JSON.stringify({...selected,boost});
    $('boostValue').textContent=(boost*100).toFixed(1)+'%';
    $('selected').textContent='Export · '+(selected===report.base?'Current':'Candidate')+
      (boost!==selected.boost?' with manual Boost (untested)':'');
    $('copytxt').hidden=true;$('copy').textContent='Copy profile';
  }
  $('keep').onclick=()=>select(report.base);
  $('choose').onclick=()=>select(report.proposal);
  $('boost').oninput=()=>updateExport(+$('boost').value);
  const amplitude=id=>10**(Math.min(0,+$(id).value)/20);
  for(const id of ['volume','comfort'])$(id).oninput=()=>{
    $(id+'Value').textContent=$(id).value+' dB';
    const group=id==='volume'?nodes:audition;
    if(group)ramp(group.bus.gain,amplitude(id),audio.currentTime);
  };
  for(const id of ['quiet','build','peak'])$(id).onclick=async()=>{
    if(paused||opening)return;
    stopComfort();opening=true;
    try{
      await audio.resume();
      if(paused||$('result').hidden)return;
      const c=comfortClips[id],tone=JSON.parse(toneText);
      if(!c)throw Error('No usable section in these recordings.');
      const p=renderer.pair(c.left,c.right,audio.sampleRate,tone,tone);
      const src=audio.createBufferSource(),bus=audio.createGain();
      src.buffer=audio.createBuffer(2,c.left.length,audio.sampleRate);
      p.a.forEach((v,i)=>src.buffer.copyToChannel(v,i));
      bus.gain.value=amplitude('comfort');
      src.connect(bus);bus.connect(audio.destination);
      audition={src,bus};
      src.onended=()=>{if(audition?.src===src)stopComfort()};
      src.start();
      $('audition').textContent='Playing · '+$(id).textContent+(id==='build'&&c.rise<6?' (weak contrast)':'');
    }catch(err){failure(err)}finally{opening=false}
  };
  $('stop').onclick=stopComfort;
  function counts({wins,losses,ties,equivalent}){
    return 'Candidate '+wins+' · Current '+losses+' · No preference '+ties+' · Equivalent '+equivalent;
  }
  function quickResult(){
    report={...session.report(),attempt:crypto.randomUUID(),headphones:device,sampleRate:audio.sampleRate,
      status:'quick',interruptions,matching:'stereo RMS',exposures,
      clips:clips.map(c=>({source:c.source,startSeconds:c.offset}))};
    const same=Preferences.same(report.base,report.proposal);
    const equivalent=report.history.filter(h=>h.stage==='combined'&&h.reason==='equivalent').length;
    const tally=counts({wins:report.proposedWins,losses:report.baselineWins,ties:report.finalTies-equivalent,equivalent});
    $('summary').textContent=report.suggested?'Suggested profile':'No clear preference';
    $('verdict').textContent='Quick preview · '+tally+
      (same?'. No change to preview.':'. A quick preview cannot confirm a profile.');
    $('verify').hidden=same||!hold.length;
    $('verifyNote').textContent=same?'':unavailable||'Optional · 10 candidate wins out of 12 required. Use the same output.';
    $('choose').disabled=same;
  }
  function verifiedResult(){
    const verification={...session.report(),exposures},d=verification.decision;
    report={...report,status:'complete',verification,profile:d.confirmed?report.proposal:report.base};
    $('summary').textContent=d.confirmed?'You preferred this profile on '+d.wins+' of 12 clips':'No clear preference';
    $('verdict').textContent='Verification · '+counts(d)+' of 12.';
    $('verify').hidden=true;
    $('verifyNote').textContent='';
  }
  function finish(){
    if(report?.status==='incomplete')verifiedResult();
    else quickResult();
    $('headphones').textContent=device;
    const table=$('profile');
    table.replaceChildren();
    for(const k of ['preset',...Preferences.keys,'boost']){
      const dt=document.createElement('dt'),dd=document.createElement('dd');
      dt.textContent=k==='preset'?'Preset':labels[k];
      const format=v=>k==='preset'?v:['bass','presence','air'].includes(k)?v+' dB':+(100*v).toFixed(2)+'%';
      dd.textContent=(report.base[k]!==report.proposal[k]?format(report.base[k])+' → ':'')+format(report.proposal[k]);
      table.append(dt,dd);
    }
    select(report.profile);
    rendered=null;show('result');
  }
  $('verify').onclick=()=>{
    if(paused||!hold.length||report.status!=='quick')return;
    if(!confirm('Still listening on '+device+'? Verify the original candidate with Boost fixed.'))return;
    stopComfort();
    clips=hold;exposures=[];
    session=Preferences.verification(report.base,report.proposal,clips,random);
    report.status='incomplete';
    report.protocol={version:1,threshold:10,denominator:12,matching:'BS.1770 stereo',seconds:10,
      clips:clips.map(({source,kind,offset})=>({source,kind,startSeconds:offset}))};
    try{prepare();show('trial')}catch(err){invalid(err)}
  };
  function invalid(err){
    if(report?.status==='incomplete'){
      report.status='invalid';report.profile=report.base;report.failure=err.message;
      report.verification={...session.partial(),exposures};
      $('verify').hidden=true;$('summary').textContent='Verification incomplete';
      $('verifyNote').textContent='No confirmation. Quick preview only.';
      select(report.base);show('result');
    }else show('setup');
    failure(err);
  }
  $('copy').onclick=async()=>{
    try{await navigator.clipboard.writeText(toneText);$('copy').textContent='Copied'}
    catch{$('copytxt').value=toneText;$('copytxt').hidden=false;$('copytxt').select()}
  };
  $('export').onclick=()=>download('AEQ-Tone.json',toneText);
  $('log').onclick=()=>download('AEQ-Session.json',JSON.stringify(report,null,2));
  $('hearA').onclick=()=>hear('a');$('hearB').onclick=()=>hear('b');
  $('transport').onclick=toggle;
  $('preferA').onclick=()=>vote('a');$('preferB').onclick=()=>vote('b');$('tie').onclick=()=>vote('tie');
  function reset(){
    stopComfort();device=null;setPaused(false);
    session=null;report=null;hold=[];clips=[];rendered=null;comfortClips={};show('setup');
  }
  $('restart').onclick=reset;
  $('cancel').onclick=()=>{
    stop();
    if(report?.status==='incomplete'){
      if(confirm('End verification? Your incomplete log will be available for download.'))
        invalid(Error('Verification cancelled.'));
      return;
    }
    if(confirm('End this test and discard your answers?')){
      reset()
    }
  };
  document.addEventListener('keydown',e=>{
    if($('trial').hidden||e.repeat||e.metaKey||e.ctrlKey||e.altKey)return;
    if(e.code==='KeyA')hear('a');else if(e.code==='KeyB')hear('b');
    else if(e.code==='Space'&&e.target?.type!=='range'){e.preventDefault();toggle()}
  });
  document.addEventListener('visibilitychange',()=>{if(document.hidden){stop();stopComfort()}});
  setInterval(()=>{if(nodes){updateTime();paint()}},90);
})();

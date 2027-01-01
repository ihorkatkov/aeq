// Synthetic QA only. Never run this fixture against a listener's session.
'use strict';
const {chromium}=require('playwright'),assert=require('node:assert/strict');
const path=require('node:path'),fs=require('node:fs'),P=require('./session');
function wav(freq,seconds){
  const n=48000*seconds,b=Buffer.alloc(44+4*n);
  b.write('RIFF');b.writeUInt32LE(b.length-8,4);b.write('WAVEfmt ',8);
  [16,1,2,48000,192000,4,16].forEach((v,i)=>b[[1,2,5,6].includes(i)?'writeUInt16LE':'writeUInt32LE'](v,[16,20,22,24,28,32,34][i]));
  b.write('data',36);b.writeUInt32LE(4*n,40);
  for(let i=0;i<n;i++){
    const t=i/48000,amp=t<10?500:t<20?500+800*(t-10):9500;
    b.writeInt16LE(amp*Math.sin(2*Math.PI*freq*t),44+4*i);
    b.writeInt16LE(amp*Math.sin(2*Math.PI*(freq+73)*t),46+4*i);
  }
  return {name:'private-'+freq+'.wav',mimeType:'audio/wav',buffer:b};
}
function seeded(){
  let seed=127;
  return ()=>seed=(Math.imul(seed,1664525)+1013904223)>>>0;
}
async function run(browser,mode){
  const page=await browser.newPage({viewport:{width:360,height:800}});
  const errors=[];
  page.on('pageerror',err=>{errors.push(err);console.error(err)});
  page.on('dialog',d=>d.message().includes('quick preview only')?d.dismiss():d.accept());
  await page.addInitScript('const next=('+seeded.toString()+')();crypto.getRandomValues=a=>{a[0]=next();return a}');
  const click=id=>page.click('#'+id,{timeout:8000});
  const read=id=>page.textContent('#'+id);
  const narrow=async()=>assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
  const download=async id=>{
    const d=page.waitForEvent('download');await click(id);
    return JSON.parse(fs.readFileSync(await (await d).path(),'utf8'));
  };
  try{
    await page.goto(require('node:url').pathToFileURL(path.resolve(__dirname,'../AEQ-Blind-AB.html')).href);
    await page.setInputFiles('#files',wav(199,60));
    await click('begin');await page.waitForSelector('#errors');
    assert.match(await read('errors'),/Confirm/);
    await page.fill('#device','QA fixture');
    const next=seeded(),random=()=>next()/2**32;
    const base={preset:'flat',bass:0,air:0,presence:0,width:1,crossfeed:0,space:0,boost:.35};
    if(mode!=="win")await page.getByText("Use a saved Tone",{exact:true}).click();
    if(mode==='tie')await page.fill('#saved',JSON.stringify(base));
    if(mode==='same'){
      const {space,boost,...legacy}=base;
      await page.fill('#saved',JSON.stringify(legacy));
    }
    if(mode==='win'){
      await click('begin');await click('hearA');
      await page.keyboard.press('b');await click('cancel');
      P.newSession('flat',random);
      await page.waitForSelector('#setup');
      await narrow();
    }
    if(mode==='cancel'){
      const {boost,...partial}=base;
      await page.fill('#saved',JSON.stringify(partial));await click('begin');
      await page.waitForSelector('#errors');assert.match(await read('errors'),/six- or eight/);
      await page.fill('#saved','');
      for(const [freqs,message] of [[[211,302],/at least three/],[[199,211,302,358],/Repeated passage/]]){
        await page.setInputFiles('#held',freqs.map(f=>wav(f,30)));
        await click('begin');await page.waitForFunction(()=>!document.getElementById('begin').disabled);
        assert.match(await read('errors'),message);
      }
    }
    await page.setInputFiles('#held',[211,267,302,358].map(f=>wav(f,30)));
    await click('begin');
    await page.waitForSelector('#trial',{timeout:10000});
    const plan=P.newSession(mode==='tie'?base:'flat',random);
    async function listen(first){
      assert(await page.isDisabled('#preferA'));
      if(first)await page.keyboard.press('a');
      await page.waitForFunction(()=>document.querySelector('#position').textContent.split(' ')[0]>=1.7);
      assert(await page.isDisabled('#tie'));
      if(first){
        await click('transport');const time=await read('position');
        await page.waitForTimeout(180);assert.equal(await read('position'),time);
        const previous=await read('volumeValue');
        await page.focus('#volume');await page.keyboard.press('ArrowLeft');
        assert.notEqual(await read('volumeValue'),previous);
        await click('transport');
      }
      await page.keyboard.press('b');
      assert(parseFloat(await read('position'))>=1.6);
      await page.waitForFunction(()=>!document.querySelector('#tie').disabled,null,{timeout:5000});
    }
    function answer(raw){return click(({a:'preferA',b:'preferB',tie:'tie'})[raw])}
    while(plan.current){
      const t=plan.current;
      await listen(plan.index===0);
      const raw=mode==='same'||(t.key&&t.key!=='space')||(!t.key&&mode==='cancel')?'tie':t.a.space>t.b.space?'a':'b';
      plan.answer(raw);await answer(raw);
    }
    await page.waitForSelector('#result');await narrow();
    if(mode==='same'){
      assert.equal(await read('summary'),'No clear preference');assert(await page.isHidden('#verify'));
    }else{
      if(mode==='cancel'){
        assert.equal(await read('summary'),'No clear preference');
        assert.equal((await download('export')).space,0);
        await click('verify');await page.waitForSelector('#trial');
        await click('cancel');await page.waitForSelector('#result');
        assert.equal(await read('summary'),'Verification incomplete');
        const log=await download('log');
        assert.equal(log.status,'invalid');assert.throws(()=>require('./replay.cjs')(log));
        assert.equal((await download('export')).space,0);await narrow();
        assert.deepEqual(errors,[]);console.log('PASS real Web Audio cancelled');return;
      }
      assert.equal(await read('summary'),'Suggested profile');
      assert.equal((await download('export')).space,1);
      const q=plan.report(),v=P.verification(q.base,q.proposal,Array(12).fill(0),random);
      await click('verify');await page.waitForSelector('#trial');
      await listen(true);
      await page.evaluate(()=>navigator.mediaDevices.dispatchEvent(new Event('devicechange')));
      for(const id of ['hearA','hearB','transport','preferA','preferB','tie','copy','export'])
        assert(await page.isDisabled('#'+id));
      assert.equal(await read('transport'),'Play');await click('resumeRoute');
      assert(await page.isDisabled('#preferA'));
      while(v.current){
        await listen(v.index===0);
        const raw=mode==='win'?v.current.side:'tie';
        v.answer(raw,false);await answer(raw);
      }
      await page.waitForSelector('#result');await narrow();
      assert.equal(await read('summary'),mode==='win'?'You preferred this profile on 12 of 12 clips':'No clear preference');
      const log=await download('log');
      assert(!JSON.stringify(log).includes('private-'));
      assert.deepEqual(log.verification.decision,v.report().decision);
      require("./replay.cjs")(log);
      if(process.env.AEQ_LOG)fs.writeFileSync(process.env.AEQ_LOG+'.'+mode,JSON.stringify(log));
      for(const id of ['quiet','build','peak']){await click(id);await page.waitForSelector('#audition:not(:empty)')}
      await click('stop');
      const tone=await download('export');assert.equal(Object.keys(tone).length,8);
      assert.equal(tone.space,mode==='win'?1:0);
      assert.equal(tone.boost,mode==='tie'?.35:0);
      await page.focus('#boost');await page.keyboard.press('ArrowRight');
      assert.match(await read('selected'),/untested/);
      assert((await download('export')).boost>tone.boost);
      assert.deepEqual((await download('log')).verification.decision,log.verification.decision);
      await click('keep');assert.equal((await download('export')).space,0);
    }
    await click('restart');await page.waitForSelector('#setup');
    assert.deepEqual(errors,[]);console.log('PASS real Web Audio',mode,browser.version());
  }catch(e){console.error(mode,await read('errors'),await read('round'),await read('summary'));throw e}
  finally{await page.close()}
}
(async()=>{
  const browser=await chromium.launch({headless:true,executablePath:process.env.CHROMIUM,args:['--mute-audio','--disable-audio-output']});
  try{await Promise.all(['win','tie','same','cancel'].map(mode=>run(browser,mode)))}
  finally{await browser.close()}
})().catch(err=>{console.error(err);process.exitCode=1});

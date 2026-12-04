// Real Electron windows, recording IPC and a synthesized local microphone.
// A separate app process takes desktop focus; an owned dialog must not collapse the main window.
const {_electron}=require('playwright-core');
const assert=require('node:assert/strict');
const fs=require('node:fs/promises'),path=require('node:path'),os=require('node:os');
const appDir=path.resolve(__dirname,'..');
const out=path.resolve(appDir,'../../reports/minimal-workspace');
const executablePath=process.env.TOPMEETING_ELECTRON||undefined;
(async()=>{
  const dir=await fs.mkdtemp(path.join(os.tmpdir(),'topmeeting-hud-'));
  const helper=path.join(dir,'other-app.cjs'),entry=path.join(dir,'fixture-app.cjs');
  await fs.writeFile(entry,`const src=${JSON.stringify(path.join(appDir,'src'))},path=require('node:path');
    const {LocalSpeech}=require(path.join(src,'local-speech.cjs'));
    global.hudFixture={ready:false};
    LocalSpeech.prototype.check=async()=>global.hudFixture.ready;
    LocalSpeech.prototype.start=async function(){this.child={kill(){}};global.hudFixture.speech=this;};
    LocalSpeech.prototype.command=async function(name){if(name==='finish')this.child=null;};
    require(path.join(src,'main.cjs'));`);
  await fs.writeFile(helper,`const {app,BrowserWindow}=require('electron');
    app.whenReady().then(()=>{global.window=new BrowserWindow({width:280,height:160,show:false});
      global.window.loadURL('data:text/html,<title>Independent focus fixture</title>');});`);
  let app,other;
  try{
    app=await _electron.launch({executablePath,args:['--user-data-dir='+path.join(dir,'meetings'),entry]});
    const main=await app.firstWindow();main.setDefaultTimeout(7000);
    const mainAction=method=>app.evaluate(({BrowserWindow},method)=>{
      const w=BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html'));
      return w[method]();
    },method);
    async function activate(client,mainApp){
      await client.evaluate(({app,BrowserWindow},mainApp)=>{
        const w=mainApp?BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html')):BrowserWindow.getAllWindows()[0];
        if(w.isMinimized())w.restore();w.show();app.focus({steal:true});w.focus();
      },mainApp);
    }
    const hudState=()=>app.evaluate(({BrowserWindow})=>{
      const main=BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html'));
      const hud=BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/overlay.html'));
      return {main:main.getBounds(),focused:main.isFocused(),min:main.isMinimized(),visible:main.isVisible(),
        hud:hud?.getBounds(),hudVisible:hud?.isVisible(),hudFocus:hud?.isFocused()};
    });
    const waitFor=async(test,name)=>{
      const deadline=Date.now()+7000;
      for(;;){
        const state=await hudState();
        if(test(state))return state;
        if(Date.now()>=deadline)throw Error(name+' '+JSON.stringify(state));
        await new Promise(res=>setTimeout(res,60));
      }
    };
    await main.waitForSelector('#welcome');
    await activate(app,true);await waitFor(s=>s.focused,'focus main');
    assert.equal((await hudState()).hudVisible,undefined);
    await main.evaluate(async()=>{
      const ac=new AudioContext(),dest=ac.createMediaStreamDestination(),osc=ac.createOscillator();
      osc.connect(dest);osc.start();await ac.resume();
      navigator.mediaDevices.getUserMedia=async()=>dest.stream.clone();
    });
    await main.locator('#create .record-brand').dblclick();
    await main.waitForSelector('#prepare:visible');
    assert.ok(await main.locator('#create').isDisabled());
    assert.equal(await main.locator('#cardActionLabel').innerText(),'准备本地转写');
    assert.equal(await main.evaluate(async()=>(await api.load()).meetings.length),0);
    await main.click('#hidePrepare');await main.locator('#create').press('Space');
    await main.waitForSelector('#prepare:visible');await main.click('#hidePrepare');
    await main.locator('#create').press('Enter');await main.waitForSelector('#prepare:visible');
    await main.click('#hidePrepare');await main.locator('#create .record-brand').click();
    await main.click('#onlyAudio');
    const panel=await app.waitForEvent('window',{predicate:p=>p.url().endsWith('/overlay.html'),timeout:1000}).catch(()=>app.windows().find(p=>p.url().endsWith('/overlay.html')));
    assert.ok(panel);panel.setDefaultTimeout(7000);
    await waitFor(s=>s.hud&&!s.hudVisible&&s.focused,'inline listening with hidden HUD');
    await main.waitForSelector('#captureControls');
    const full=await hudState();
    await fs.mkdir(out,{recursive:true});
    assert.equal(await main.locator('#inlineCaption').innerText(),'仅录音');
    assert.equal(await main.locator('#cardActionLabel').innerText(),'录音中');
    assert.ok(await main.locator('#create').isDisabled());
    await main.locator('#pause').click();await main.waitForFunction(()=>$('recordState').textContent==='已暂停' && $('cardActionLabel').textContent==='已暂停');
    await main.locator('#pause').click();
    await main.locator('#captureControls').screenshot({path:path.join(out,'windows-listening-inline.png')});

    // This second BrowserWindow belongs to the recorder. Moving focus inside
    // this app (including opening a modal) must preserve the expanded state.
    await app.evaluate(async({BrowserWindow})=>{
      const parent=BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html'));
      const dialog=new BrowserWindow({parent,modal:true,width:200,height:120,show:false});
      await dialog.loadURL('data:text/html,<title>Owned dialog</title>');dialog.show();dialog.focus();
    });
    await new Promise(res=>setTimeout(res,420));
    assert.equal((await hudState()).min,false);assert.equal((await hudState()).hudVisible,false);
    await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows().find(w=>w.isModal()).close());
    await activate(app,true);

    other=await _electron.launch({executablePath,args:['--user-data-dir='+path.join(dir,'external'),helper]});
    await other.firstWindow();
    await activate(other,false);
    await waitFor(s=>s.min&&!s.focused&&s.hudVisible&&s.hud.height===80,'switch to another app');
    await panel.waitForSelector('body[data-compact=true]');
    const small=await hudState();
    assert.equal(small.hud.width,352);
    await panel.emulateMedia({colorScheme:'dark'});
    assert.equal(await panel.locator('body').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(255, 255, 255)');
    assert.deepEqual(full.hud,small.hud);
    assert.ok(await panel.locator('time').isVisible());
    await panel.locator('#pause').click();
    await main.waitForSelector('body[data-recording=true]',{state:'attached'});
    await panel.waitForSelector('body[data-paused=true][data-compact=true]');
    assert.equal((await hudState()).min,true);
    assert.equal((await hudState()).hudFocus,false);
    await panel.locator('#pause').click();
    await panel.waitForSelector('body[data-paused=false][data-compact=true]');

    await panel.locator('#compactOpen').click();
    await waitFor(s=>s.focused&&!s.min&&!s.hudVisible,'independent expand control');
    assert.deepEqual((await hudState()).main,full.main);
    await mainAction('minimize');
    await waitFor(s=>s.min&&s.hudVisible,'minimize into HUD');
    await panel.locator('#caption').dblclick();
    await waitFor(s=>s.focused&&!s.min&&!s.hudVisible,'double click from minimized');
    await mainAction('hide');
    await waitFor(s=>!s.visible&&s.hud.height===80&&s.hudVisible,'hidden main');
    await panel.locator('#caption').dblclick();
    await waitFor(s=>s.focused&&s.visible&&!s.hudVisible,'open hidden main');
    await main.locator('#pause').click();
    await main.waitForFunction(()=>$('recordState').textContent==='已暂停');
    await activate(other,false);
    await waitFor(s=>s.min&&s.hud.height===80&&s.hudVisible,'switch apps while paused');
    await panel.locator('#end').click();
    await waitFor(s=>s.min&&!s.hudVisible,'background stop stays in background');
    await main.waitForFunction(()=>!recorder && !busy);
    await activate(app,true);
    await app.evaluate(()=>{global.hudFixture.ready=true;});
    await main.locator('#create .record-card-action').dblclick();
    await main.waitForSelector('#captureControls');
    await waitFor(s=>s.focused&&!s.hudVisible,'reuse panel on next recording');
    const text='这个星期先在两间会议室试点，然后逐段回听，确认每个人说了什么。';
    const later='回听的时候记下两个人同时发言的时间。';
    const speech=(type,text,start=0)=>app.evaluate((_electron,event)=>global.hudFixture.speech.onEvent(event),{
      type,text,speaker:'林悦',speakerID:'lin',start,end:start+1
    });
    await speech('final','先把试点范围定下来。');
    await speech('partial',text,1);
    await main.waitForFunction(text=>$('inlineCaption').getAttribute('aria-label')==='实时字幕，'+text,text);
    await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html')).setContentSize(1080,720));
    await main.locator('#captureControls').screenshot({path:path.join(out,'windows-listening-inline.png')});
    await main.screenshot({path:path.join(out,'windows-foreground-listening.png')});
    await mainAction('minimize');
    await waitFor(s=>s.min&&s.hud.height===80&&s.hudVisible,'second session compact');
    await panel.waitForFunction(text=>document.querySelector('#caption').getAttribute('aria-label')==='实时字幕，'+text,text);
    assert.equal(await panel.locator('#speaker').textContent(),'林悦');
    assert.ok(await panel.locator('#compactOpen svg').isVisible());
    const shown=await panel.locator('#caption').innerText();
    assert.ok(text.endsWith(shown)&&shown.length>=5&&shown.length<text.length);
    await panel.mouse.move(65,19);
    await panel.screenshot({path:path.join(out,'windows-overlay-compact.png'),omitBackground:true});
    await speech('partial',later,2);
    await panel.waitForFunction(text=>document.querySelector('#caption').getAttribute('aria-label')==='实时字幕，'+text,later);
    await panel.locator('#pause').click();
    await panel.waitForSelector('body[data-paused=true]');
    await activate(app,true); // Taskbar/Alt+Tab restore and focus use native main-window events.
    await waitFor(s=>s.focused&&!s.min&&!s.hudVisible,'restore from system');
    await main.waitForFunction(text=>$('inlineCaption').getAttribute('aria-label')==='实时字幕，'+text && $('recordState').textContent==='已暂停',later);
    await main.locator('#record').click();
    await waitFor(s=>!s.hudVisible,'no always-on-top panel after ending');
    await main.waitForFunction(()=>!recorder && !busy);
    assert.deepEqual(await main.evaluate(async()=>(await api.load()).meetings.map(m=>m.recordings.length)),[1,1]);
    console.log('PASS: actual independent app focus, owned modal, minimize/restore/hide, compact subtitles, expand and double-click, background pause/resume/end, foreground live captions and persisted local/record-only sessions and no idle HUD.');
  }finally{
    await other?.close().catch(()=>{});
    if(app){
      // An assertion can fail while recording. Release the test profile even then.
      await app.evaluate(({app})=>app.exit(0)).catch(()=>{});
      await app.close().catch(()=>{});
    }
    await fs.rm(dir,{recursive:true,force:true});
  }
})().catch(e=>{console.error(e);process.exitCode=1;});

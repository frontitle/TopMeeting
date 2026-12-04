const {_electron}=require('playwright-core');
const assert=require('node:assert/strict');
const fs=require('node:fs/promises');
const os=require('node:os');
const path=require('node:path');

const appDir=path.resolve(__dirname,'..');
const out=path.resolve(appDir,'../../reports/minimal-workspace');
const dayBefore=days=>new Date(Date.now()-days*86400000).toISOString();
const meeting=(id,title,days,project='')=>({
  id,title,date:dayBefore(days),project,notes:'',context:'',duration:0,recordings:[],speakers:[],lines:[]
});

(async()=>{
  const profile=await fs.mkdtemp(path.join(os.tmpdir(),'topmeeting-minimal-'));
  const first=meeting('roadmap','产品体验周会',0,'产品设计');
  first.duration=992;
  first.speakers=[{id:'lin',name:'林悦'},{id:'chen',name:'陈晨'},{id:'guest',name:'说话人 3'}];
  first.lines=[
    {id:'opening',start:12,end:30,speaker:'林悦',speakerID:'lin',text:'本周的试点先安排在两间会议室。小会议室测日常讨论，大会议室留给远处发言和多人抢话。'},
    {id:'ask',start:165,end:187,speaker:'陈晨',speakerID:'chen',text:'第一次开会的人应该能直接开始。语音模型没有准备好，也要给他一个先录音的选择。'},
    {id:'speaker',start:424,end:451,speaker:'说话人 3',speakerID:'guest',text:'我来约参加试点的同事。可以先让他们自己标注说话人，再观察哪个步骤还需要解释。'},
    {id:'plan',start:876,end:910,speaker:'林悦',speakerID:'lin',text:'周五之前各做一次完整回听。把错分的人和漏掉的原话整理在同一张表里，我们下次一起看。'}
  ];
  first.notes=[
    '## 两间会议室，先做一次完整试点',
    '小会议室用于日常讨论，大会议室用于远处发言与抢话。两组都保留原音，方便逐段核对。[00:12]',
    '### 第一次录音',
    '首次使用时提供两条路径。准备好本地模型后实时转写，也可以先开始录音。[02:45]',
    '### 说话人标注',
    '试点同事会自行标注发言人。观察他们能否找到姓名入口，以及能否把同一人的两段发言归到一起。[07:04]',
    '> 周五前完成两次回听，把漏掉的原话和分错的说话人记录到同一张表。[14:36]'
  ].join('\n\n');
  const design=meeting('review','设计走查与下轮排期',1,'产品设计');
  design.lines=[{id:'reviewline',speaker:'林悦',start:2,end:8,text:'先演示一下新的标注入口。'}];
  const untitled=meeting('unnamed','新会议',4);
  untitled.lines=[{id:'draftline',speaker:'陈晨',start:3,end:11,text:'我们先听一段会议室里的录音。'}];
  const history=meeting('weekly','研发进度同步',9);
  await fs.writeFile(path.join(profile,'meetings.json'),JSON.stringify([first,design,untitled,history]));
  await fs.mkdir(out,{recursive:true});
  let app;
  try{
    app=await _electron.launch({executablePath:process.env.TOPMEETING_ELECTRON||undefined,args:['--user-data-dir='+profile,'--disable-background-networking',appDir]});
    const p=await app.firstWindow(),errors=[];
    p.on('pageerror',err=>errors.push(err.message));
    p.setDefaultTimeout(7000);
    async function size(width,height){
      await app.evaluate(({BrowserWindow},[w,h])=>BrowserWindow.getAllWindows()[0].setContentSize(w,h),[width,height]);
      await p.waitForFunction(w=>innerWidth===w,width);
    }
    async function capture(name){
      await p.mouse.move(5,5);
      await p.screenshot({path:path.join(out,'windows-'+name+'.png'),animations:'disabled'});
    }
    await size(1200,760);
    await p.emulateMedia({colorScheme:'light'});
    await p.waitForSelector('#notes h4');
    const header=()=>p.evaluate(()=>{
      const overlay=navigator.windowControlsOverlay;
      return {
        width:innerWidth,visible:overlay.visible,available:overlay.getTitlebarAreaRect().toJSON(),
        card:$('create').getBoundingClientRect().toJSON(),
        title:$('title').getBoundingClientRect().toJSON(),more:$('meetingMenu').getBoundingClientRect().toJSON(),
        people:$('people').getBoundingClientRect().toJSON()
      };
    });
    function checkControls(h){
      assert.ok(h.visible && h.available.width>0,'Window Controls Overlay should expose its native safe rectangle');
      assert.ok(h.card.top>=h.available.bottom || (h.card.left>=h.available.left && h.card.right<=h.available.right),'Recording card intersects native controls');
      assert.ok(h.more.right<=h.available.right && h.title.right<=h.more.left,'Title or meeting actions intersect native controls');
      assert.ok(h.people.top>=h.available.bottom && h.title.bottom<=h.people.top,'Meeting metadata must follow the title row');
    }
    checkControls(await header());
    await p.emulateMedia({colorScheme:'light'});
    await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows()[0].maximize());
    await p.waitForFunction(()=>innerWidth!==1200 || innerHeight!==760);
    checkControls(await header());
    await app.evaluate(({BrowserWindow})=>BrowserWindow.getAllWindows()[0].unmaximize());
    await size(680,680);
    checkControls(await header());
    // On a non-Windows host, exercise the layout with right-side controls at
    // minimum width too. Native buttons remain the host platform's own.
    await p.evaluate(()=>document.documentElement.style.setProperty('--window-controls-right','150px'));
    const narrow=await header();
    assert.ok(narrow.more.right<=narrow.width-150 && narrow.title.right<=narrow.more.left);
    await p.click('#meetingMenu summary');assert.ok(await p.locator('#add').isVisible());await p.click('#meetingMenu summary');
    await p.click('#people');await p.waitForSelector('#peopleDialog[open]');
    assert.equal(await p.locator('.meeting-head').evaluate(el=>getComputedStyle(el).getPropertyValue('app-region')),'no-drag');
    await p.click('#closePeople');
    await p.evaluate(()=>document.documentElement.style.removeProperty('--window-controls-right'));
    assert.equal(await app.evaluate(({nativeTheme})=>nativeTheme.themeSource),'light');
    await p.emulateMedia({colorScheme:'dark'});
    assert.equal(await p.locator('main').evaluate(el=>getComputedStyle(el).backgroundColor),'rgb(248, 249, 252)');
    checkControls(await header());
    await p.emulateMedia({forcedColors:'active',reducedMotion:'reduce'});
    assert.ok(await p.locator('#create').evaluate(el=>matchMedia('(forced-colors:active)').matches && getComputedStyle(el).borderTopStyle==='solid' && getComputedStyle(el).transitionDuration==='0s'));
    await p.emulateMedia({colorScheme:'light',forcedColors:'none',reducedMotion:'no-preference'});await size(1200,760);

    assert.ok(await p.getByRole('button',{name:'开始录音',exact:true}).isVisible());
    assert.equal(await p.locator('#archiveTools').isVisible(),false);
    assert.equal(await p.locator('.meeting-row').count(),4);
    assert.ok(await p.locator('.meeting-name').filter({hasText:'我们先听一段'}).isVisible());
    assert.equal(await p.locator('.transcript').isVisible(),false);
    await capture('notes');
    if(process.env.TOPMEETING_CAPTURE_NATIVE_HEADER){
      const output=path.resolve(out,'../integrated-header/windows-window.png');
      await fs.mkdir(path.dirname(output),{recursive:true});
      await p.emulateMedia({colorScheme:'dark'});
      await p.waitForFunction(()=>!$('create').disabled && $('title').value==='产品体验周会' && $('notes').innerText.includes('两间会议室') && matchMedia('(prefers-color-scheme:dark)').matches);
      const id=await app.evaluate(({app,BrowserWindow})=>{
        const win=BrowserWindow.getAllWindows()[0];win.show();app.focus({steal:true});win.focus();return win.getMediaSourceId();
      });
      await p.screenshot(); // Wait for the renderer compositor and its fonts.
      const capture=require('node:util').promisify(require('node:child_process').execFile);
      let ink=0;
      for(let attempt=0;attempt<12 && ink<160;attempt++){
        if(process.platform==='darwin'){
          await capture('/usr/sbin/screencapture',['-x','-o','-l'+id.split(':')[1],output],{timeout:8000});
        }else{
          const nativeWindow=await app.evaluate(async({BrowserWindow,desktopCapturer},id)=>{
            const {width,height}=BrowserWindow.getAllWindows()[0].getBounds();
            const sources=await desktopCapturer.getSources({types:['window'],thumbnailSize:{width,height}});
            return sources.find(source=>source.id===id)?.thumbnail.toDataURL();
          },id);
          assert.ok(nativeWindow,'Native window screen capture unavailable');
          await fs.writeFile(output,Buffer.from(nativeWindow.split(',')[1],'base64'));
        }
        // OS window capture can briefly return the last presented (loading)
        // frame. Verify that the reading area in the actual PNG has content.
        ink=await app.evaluate(({nativeImage},output)=>{
          const image=nativeImage.createFromPath(output).resize({width:480,height:304});
          const bytes=image.toBitmap();
          let count=0;
          for(let y=60;y<240;y++)for(let x=138;x<456;x++){
            const at=(y*480+x)*4;
            if(bytes[at]<175 && bytes[at+1]<162 && bytes[at+2]<155)count++;
          }
          return count;
        },output);
        if(ink<160)await new Promise(resolve=>setTimeout(resolve,200));
      }
      assert.ok(ink>=160,'Native screenshot is missing its notes document');
      console.log('Captured a populated native window with '+ink+' sample text pixels.');
      await p.emulateMedia({colorScheme:'light'});
    }

    await p.locator('#notes .source-time').nth(2).click();
    await p.waitForSelector('[data-line-id=speaker]:focus');
    assert.equal(await p.locator('.notes').isVisible(),false);
    await capture('transcript');
    await p.locator('[data-line-id=speaker] .speaker').click();
    await p.fill('#speakerQuery','陈');
    await p.waitForSelector('#speakerOptions .speaker-option');
    await capture('speaker');
    await p.keyboard.press('Escape');
    await p.locator('[data-meeting-id=review] .meeting-row').click();
    assert.equal(await p.locator('#transcriptTitle').getAttribute('aria-pressed'),'true');
    await p.locator('[data-meeting-id=roadmap] .meeting-row').click();
    assert.equal(await p.locator('#transcriptTitle').getAttribute('aria-pressed'),'true');
    await p.locator('[data-meeting-id=unnamed] .meeting-row').click();
    assert.equal(await p.locator('#title').inputValue(),'');
    assert.equal(await p.locator('#title').getAttribute('placeholder'),'我们先听一段会议室里的录音。');
    await p.locator('#title').focus();await p.locator('#title').press('Tab');
    assert.equal(await p.evaluate(async()=>(await api.load()).meetings.find(m=>m.id==='unnamed').title),'新会议');
    await p.locator('#title').fill('会议室回听');await p.locator('#title').press('Tab');
    await p.waitForFunction(()=>current()?.title==='会议室回听');
    await p.locator('[data-meeting-id=roadmap] .meeting-row').click();
    await p.click('#notesTitle');
    await size(700,620);
    assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
    assert.ok(await p.locator('.meeting-row').first().isVisible());
    await capture('narrow');
    await p.emulateMedia({colorScheme:'dark',reducedMotion:'reduce'});
    await capture('system-dark');
    await p.locator('#create').click();
    await p.waitForSelector('#prepare:visible');
    assert.equal(await p.locator('#meetings .meeting-row').count(),4);
    await p.click('#hidePrepare');
    await p.keyboard.press('Control+n');
    await p.waitForSelector('#prepare:visible');
    assert.equal(await p.locator('#meetings .meeting-row').count(),4);
    await p.click('#hidePrepare');
    const resume=p.getByRole('button',{name:'继续会议',exact:true});
    assert.ok(await resume.isVisible());
    await resume.click();
    await p.waitForSelector('#prepare:visible');
    assert.equal(await p.evaluate(()=>preparation.id==='roadmap' && !preparation.newMeeting),true);
    await p.click('#hidePrepare');
    assert.equal(await p.evaluate(()=>document.activeElement.id),'resumeMeeting');
    await p.click('#libraryToggle');
    await p.click('#manualMeeting');
    await p.waitForSelector('.line-text:focus');
    assert.equal(await p.locator('#meetings .meeting-row').count(),5);
    assert.deepEqual(errors,[]);
    console.log('PASS: isolated Electron single-pane reader, indexed titles, source navigation, speaker popup, sticky tabs, compact/dark layouts, global new recording and existing-meeting resume.');
  }finally{
    await app?.close();
    await fs.rm(profile,{recursive:true,force:true});
  }
})().catch(error=>{console.error(error);process.exitCode=1;});

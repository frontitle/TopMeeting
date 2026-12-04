const {chromium}=require('playwright-core');
const path=require('node:path'),assert=require('node:assert/strict');
(async()=>{
 const browser=await chromium.launch({channel:'chrome',headless:true});
 try {
 const page=await browser.newPage({viewport:{width:1380,height:880},colorScheme:'light'});
 const root=path.resolve(__dirname,'../../..');
 const output=path.join(root,'reports/silver-client-qa/windows');require('node:fs').mkdirSync(output,{recursive:true});
 const errors=[];page.on('pageerror',e=>errors.push(e.message));
 await page.addInitScript(()=>{
  window.fixture={meetings:[],config:{},accounts:['feishu','google','notion','ding','tencent'].map(id=>({id,name:id})),installed:false,fail:true,mic:0};
  navigator.mediaDevices.getUserMedia=async()=>{fixture.mic++;throw Object.assign(new Error('denied'),{name:'NotAllowedError'});};
  function create(){const m={id:crypto.randomUUID(),title:'产品会议',date:new Date().toISOString(),lines:[],notes:'',recordings:[],duration:0};fixture.meetings.unshift(m);return m;}
  window.api={editTrack:async(id,row,index,patch)=>{
      const item=fixture.meetings.find(m=>m.id===id).overlapPassages.find(p=>p.id===row).tracks[index];
      if(patch.speaker)item.label=patch.speaker;
      if(patch.text)item.text=patch.text;
      if(patch.confirm||patch.text){item.textConfirmed=true;delete item.excluded;}
      if(patch.exclude)item.excluded=true;
    },labelOverlapPair:async(id,row,names)=>{
      const p=fixture.meetings.find(m=>m.id===id).overlapPassages.find(p=>p.id===row);
      if(names)p.participants=names.map(name=>({id:'name:'+name,name}));else delete p.participants;
    },dismissPassage:async(id,row)=>{const m=fixture.meetings.find(m=>m.id===id);m.overlapPassages=m.overlapPassages.filter(p=>p.id!==row);},
    line:async(id,row,patch)=>Object.assign(fixture.meetings.find(m=>m.id===id).lines.find(l=>l.id===row),patch),
    load:async()=>structuredClone(fixture),create:async()=>create(),checkModels:async()=>fixture.installed,
    installModels:async()=>{if(fixture.fail)throw Error('network');fixture.installed=true;},onModelProgress:()=>{},onDelta:()=>{},onUpdate:handler=>window.meetingUpdated=handler,onUpdateStatus:handler=>window.notifyUpdate=handler,
    updateStatus:async()=>({phase:'idle',version:'test',action:'check'}),
    updateAction:async action=>{fixture.lastUpdateAction=action;return {phase:'ready',version:'test',action:'install'};},onEndListening:()=>{},onTogglePause:()=>{},onSpeechError:()=>{},
    trash:async(id,val)=>fixture.meetings.find(m=>m.id===id).deletedAt=val,edit:async(id,patch)=>Object.assign(fixture.meetings.find(m=>m.id===id),patch)};
 });
 await page.goto(require('node:url').pathToFileURL(path.join(root,'apps/windows/src/index.html')).href);
 await page.waitForSelector('#welcome:visible');await page.click('#create');await page.waitForSelector('#prepare:visible');
 await page.click('#hidePrepare');await page.click('#create');assert.equal(await page.evaluate(()=>fixture.meetings.length),0);
 await page.waitForSelector('#prepare:visible');assert.equal(await page.evaluate(()=>fixture.mic),0);
 await page.screenshot({path:path.join(output,'first-recording.png')});
 await page.click('#prepareAction');await page.waitForFunction(()=>document.querySelector('#prepareAction').textContent==='重试下载' && document.querySelector('#cardActionLabel').textContent==='模型准备未完成');
 await page.evaluate(()=>fixture.fail=false);await page.click('#prepareAction');await page.waitForFunction(()=>document.querySelector('#prepareTitle').textContent==='本地模型已就绪' && document.querySelector('#cardActionLabel').textContent==='模型已就绪');
 assert.equal(await page.evaluate(()=>fixture.mic),0);
 await page.click('#prepareAction');await page.waitForFunction(()=>document.querySelector('#notice').textContent.includes('允许麦克风'));
 await page.evaluate(async()=>{
  if(fixture.meetings.length)throw Error('Permission denial left an empty meeting');
  notice('');const m=await api.create();m.title='产品体验复盘';m.duration=1080;m.recordings=['fixture'];m.speakers=[{id:'a',name:'林悦'}];
  m.lines=[{id:'1',speaker:'林悦',text:'先看第一次开会的体验。点下录音时就应该知道下一步要做什么。'},{id:'2',speaker:'陈晨',text:'文档可以在会议结束后提示一次，下次需要时再绑定。'}];
  m.notes='## 核心摘要\n首次使用时，在需要操作的位置说明下一步。[00:04]\n\n## 决策\n模型准备完成后由用户开始录音。';await reload();
 });
 await page.waitForSelector('#docHint:visible');await page.click('#connectDocs');await page.waitForSelector('#dialog[open] #docsPane:visible');await page.selectOption('#service','notion');assert.equal(await page.locator('#accountFields input').count(),2);await page.click('#close');
 await page.evaluate(()=>{fixture.installed=false;});
 await page.getByRole('button',{name:'继续会议',exact:true}).click();
 await page.waitForSelector('#prepare:visible');
 assert.equal(await page.evaluate(()=>preparation.id===selected && !preparation.newMeeting),true);
 await page.click('#hidePrepare');
 assert.equal(await page.evaluate(()=>document.activeElement.id),'resumeMeeting');
 // Local two-voice recovery belongs to the interval, even if no original ASR line survived.
 await page.evaluate(async()=>{
   const m=fixture.meetings[0];m.lines[0].start=1;m.lines[0].end=10;m.speakers[0].name='新姓名';
   const p={id:'overlap',start:3,end:5,tracks:[{text:'我先说',speakerID:'a',label:'旧姓名'},{text:'等一下'}]};
   m.overlapPassages=[p,p,{start:15,end:17,tracks:[{text:'有补充'},{text:'我同意'}]}];
   await reload();
 });
 assert.equal(await page.locator('.separated').count(),2);
 assert.equal(await page.locator('.separated .track-name').first().textContent(),'新姓名');
 assert.equal(await page.locator('.separated .track-name').nth(1).textContent(),'声音 B · 身份待确认');
 assert.equal(await page.locator('#lines').locator(':scope > *').nth(1).getAttribute('class'),'separated');
 assert.equal(await page.locator('details.separated[open]').count(),0);
 await page.click('.source-time');assert.equal(await page.locator('.line:focus').count(),1);
 await page.locator('.line .speaker').first().click();await page.fill('#speakerQuery','晓珊');await page.press('#speakerQuery','Enter');
 await page.waitForFunction(()=>document.querySelector('.line .speaker').textContent==='晓珊');
 await page.locator('details.separated summary').first().click();
 await page.locator('.separated .pair-button').first().click();
 assert.equal(await page.inputValue('#pairFirst'),'新姓名');
 await page.fill('#pairSecond','林悦');await page.click('#pairConfirm');
 await page.waitForFunction(()=>document.querySelector('.separated summary').textContent.includes('新姓名 + 林悦'));
 assert.equal(await page.evaluate(()=>fixture.meetings[0].overlapPassages[0].tracks.some(t=>t.textConfirmed)),false);
 await page.locator('.separated .pair-button').first().click();await page.click('#pairRemove');
 await page.waitForFunction(()=>!document.querySelector('.separated summary').textContent.includes('同时发言'));
 await page.locator('.separated .track-name').nth(1).click();await page.fill('#speakerQuery','林悦');await page.press('#speakerQuery','Enter');
 await page.waitForFunction(()=>document.querySelectorAll('.track-name')[1].textContent==='林悦');
 await page.locator('.separated textarea').nth(1).fill('补充方案');await page.locator('.separated textarea').nth(1).press('Tab');
 await page.waitForFunction(()=>fixture.meetings[0].overlapPassages[0].tracks[1].textConfirmed);
 await page.locator('.separated .track-verify').first().click();await page.waitForFunction(()=>fixture.meetings[0].overlapPassages[0].tracks[0].textConfirmed);
 await page.evaluate(async()=>{fixture.reviews={[selected]:{phase:'running',index:1,total:1}};await reload();});
 await page.waitForSelector('#reviewStatus:visible');assert.equal(await page.locator('#reviewOverlap').isDisabled(),true);
 await page.evaluate(async()=>{delete fixture.reviews;await reload();});
 await page.evaluate(async()=>{fixture.savedLines=fixture.meetings[0].lines;fixture.meetings[0].lines=[];await reload();});
 assert.equal(await page.locator('#emptyLines').isVisible(),false);
 assert.equal(await page.locator('.separated').count(),2);
 await page.locator('.separated .quiet-action').first().click();
 await page.waitForFunction(()=>fixture.meetings[0].overlapPassages.length===1);
 await page.evaluate(async()=>{fixture.meetings[0].lines=fixture.savedLines;delete fixture.meetings[0].overlapPassages;await reload();});
 // Completed local results appear as ordinary editable speaker rows in their
 // original interval, including when a review notification is delivered twice.
 await page.evaluate(async()=>{
   const m=fixture.meetings[0];fixture.previous=m.lines;
   m.lines=[{id:'lead',start:1,end:3,text:'现在开始讨论。',speaker:'顾言'},
     {id:'raw',start:4,end:6,text:'这个可以！',speaker:'顾言'},
     {id:'tail',start:8,end:9,text:'下一项。',speaker:'顾言'}];
   m.overlapPassages=[{id:'stems',recording:m.recordings[0],start:4,end:6,draft:true,tracks:[
     {text:'前一句这个可以后一句',timelineText:'这个可以',speakerID:'a'},
     {text:'周五见',timelineText:'周五见',label:'林悦'}]}];
   selectPane('transcript');
   await meetingUpdated(m.id);await meetingUpdated(m.id);
 });
 const split=page.locator('[data-line-id="overlap:stems:1"]');
 assert.deepEqual(await page.locator('#lines .line .line-text').allTextContents(),['现在开始讨论。','这个可以','周五见','下一项。']);
 assert.equal(await split.locator('.speaker').innerText(),'林悦');
 await split.locator('.line-text').fill('周五上午见');await split.locator('.line-text').press('Tab');
 await page.waitForFunction(()=>fixture.meetings[0].overlapPassages[0].tracks[1].text==='周五上午见');
 await page.evaluate(()=>reload());assert.equal(await split.locator('.recovered-status').innerText(),'分轨 · 已核对');
 await split.locator('.speaker').click();await page.fill('#speakerQuery','顾小宁');await page.press('#speakerQuery','Enter');
 await page.waitForFunction(()=>document.querySelector('[data-line-id="overlap:stems:1"] .speaker').textContent==='顾小宁');
 await split.hover();await split.locator('.line-remove').click();await split.waitFor({state:'detached'});
 await page.locator('.separated summary').click();
 assert.equal(await page.locator('.source-quote').innerText(),'原始实录\n这个可以！');
 await page.getByRole('button',{name:'恢复到实录'}).click();await split.waitFor();
 await page.locator('.separated summary').click();
 await page.screenshot({path:path.join(output,'timeline-overlap.png')});
 await page.evaluate(async()=>{const m=fixture.meetings[0];m.lines=fixture.previous;delete m.overlapPassages;await reload();});
 await page.setViewportSize({width:740,height:700});await page.locator('.workspace-switch [data-pane=notes]').click();
 assert.equal(await page.locator('.notes').isVisible(),true);assert.equal(await page.locator('.transcript').isVisible(),false);
 await page.locator('.workspace-switch [data-pane=transcript]').click();
 await page.setViewportSize({width:1380,height:880});
 await page.screenshot({path:path.join(output,'workspace-light.png')});
 await page.emulateMedia({colorScheme:'dark'});await page.setViewportSize({width:1000,height:680});await page.evaluate(()=>new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done))));await page.screenshot({animations:'disabled',path:path.join(output,'workspace-dark.png')});
 assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
 await page.click('#hideDocHint');await page.evaluate(()=>reload());assert.equal(await page.locator('#docHint').isVisible(),false);
 await page.click('#meetingMenu summary');
 await page.getByRole('button',{name:'删除会议',exact:true}).click();
 await page.waitForSelector('#welcome:visible');
 await page.click('#libraryToggle');await page.click('label:has(#trash)');
 await page.waitForFunction(()=>$('title').value==='产品体验复盘');
 await page.click('#meetingMenu summary');await page.getByRole('button',{name:'恢复会议',exact:true}).click();
 await page.waitForSelector('#welcome:visible');await page.click('#drawerClose');
 await page.waitForFunction(()=>$('title').value==='产品体验复盘'&&!$('trash').checked);
 await page.locator('.archive-row').hover();await page.click('.archive-manage');await page.click('#archiveTrash');
 await page.click('#libraryToggle');await page.click('label:has(#trash)');
 assert.equal(await page.locator('#resumeMeeting').isVisible(),false);
 await page.click('#people');assert.equal(await page.locator('#peopleList input').count(),0);
 assert.equal(await page.locator('#peopleList .voice-name').textContent(),'新姓名');await page.click('#closePeople');
 await page.locator('.archive-row').hover();await page.click('.archive-manage');await page.click('#archiveTrash');await page.click('#drawerClose');await page.waitForFunction(()=>document.querySelector('#title').value==='产品体验复盘');
 await page.click('#settings');await page.waitForSelector('#dialog[open]');
 await page.locator('#modelTab').focus();await page.keyboard.press('End');assert.equal(await page.locator('#updatesTab').getAttribute('aria-selected'),'true');
 await page.click('#updatesTab');await page.waitForFunction(()=>!document.querySelector('#updateAction').disabled);
 await page.evaluate(()=>notifyUpdate({phase:'downloadFailed',version:'test',next:'0.16.0',action:'download'}));
 await page.getByRole('button',{name:'重试下载'}).click();
 assert.equal(await page.evaluate(()=>fixture.lastUpdateAction),'download');
 await page.getByRole('button',{name:'安装并重启'}).waitFor();
 await page.click('#close');
 await page.evaluate(async()=>{
  const audio=new AudioContext(), oscillator=audio.createOscillator(), destination=audio.createMediaStreamDestination();
  oscillator.connect(destination);oscillator.start();await audio.resume();
  navigator.mediaDevices.getUserMedia=async()=>destination.stream.clone();
  fixture.chunks=0;fixture.stops=0;
  let starts=0;
  api.start=async id=>{if(id!==fixture.meetings[0].id)throw Error('Resume targeted another meeting');starts++;fixture.chunks=0;};api.overlay=async()=>{};
  api.chunk=async bytes=>{if(bytes.length)fixture.chunks++;};
  api.stop=async duration=>{if(!fixture.chunks || duration<=0)throw Error('Audio was not flushed before stop');fixture.stops++;};
  const before=JSON.stringify(fixture.meetings);
  await Promise.all([$('resumeMeeting').onclick(),$('resumeMeeting').onclick()]);
  if(preparation.newMeeting || preparation.id!==selected)throw Error('Resume prepared a new meeting');
  await Promise.all([$('onlyAudio').onclick(),$('onlyAudio').onclick()]);
  if(starts!==1 || JSON.stringify(fixture.meetings)!==before || !$('resumeMeeting').hidden)throw Error('Repeat resume changed existing history or started twice');
  if(!$('trash').disabled || !$('moveToTrash').disabled || !recorder)throw Error('Recording library can switch or delete mid-capture');
  await new Promise(done=>setTimeout(done,350));
  // A device failure also dispatches a stop event without a click in the app.
  recorder.stop();
  await new Promise((resolve,reject)=>{
    const deadline=Date.now()+5000;
    const interval=setInterval(()=>{
      if(!recorder && !busy && $('notice').textContent.includes('中断')){clearInterval(interval);resolve();}
      else if(Date.now()>deadline){clearInterval(interval);reject(Error('Unexpected stop left a session open'));}
    },25);
  });
  if(fixture.stops!==1 || !$('notice').textContent.includes('中断'))throw Error('Interrupted capture was not saved');
  await begin(false);await new Promise(done=>setTimeout(done,350));await togglePause();await finish();
  if(fixture.stops!==2 || $('trash').disabled)throw Error('Next recording did not finish');
  await begin(false);await new Promise(done=>setTimeout(done,350));
  // Simulate an unavailable worklet port, while the real MediaRecorder still holds its final chunk.
  source={disconnect(){}};
  context={state:'running',async close(){}};
  node={disconnect(){},port:{postMessage(){
    if(recorder.state!=='inactive')throw Error('Recorder still running during speech drain');
    throw Error('Closed worklet port');
  }}};
  await action(finish);
  if(fixture.stops!==3 || !$('notice').textContent.includes('Closed worklet port'))throw Error('Speech drain failure lost audio');
  await begin(false);
  await new Promise(done=>setTimeout(done,350));
  let receivedOffset=-1, attempts=0, stopCalls=0;
  api.chunk=async (bytes,offset)=>{
    if(receivedOffset===-1)receivedOffset=offset;
    if(receivedOffset!==offset)throw Error('Retry changed the offset');
    if(++attempts<=2)throw Error('Disk full');
  };
  api.stop=async()=>{if(++stopCalls===1)throw Error('Metadata write failed');};
  await action(finish);
  if($('record').textContent!=='重试保存' || !recorder || recorder.state!=='inactive' || stopCalls)throw Error('Unsaved audio was discarded');
  await $('record').onclick();
  if(!recorder || stopCalls!==1 || !$('notice').textContent.includes('Metadata write failed'))throw Error('Metadata retry lost');
  await $('record').onclick();
  if(recorder || attempts!==3 || stopCalls!==2)throw Error('Retry duplicated the audio or did not commit');
  await begin(false);
  await new Promise(done=>setTimeout(done,350));
  api.chunk=async()=>{};api.stop=async()=>'本地语音引擎响应超时';
  await action(finish);
  if(recorder || !$('notice').textContent.includes('录音已保存，部分字幕可能缺失'))throw Error('Speech timeout hid the audio save outcome');
  const sample = new MediaRecorder(destination.stream,{mimeType:'audio/webm;codecs=opus'});
  const sampleData = new Promise(resolve=>{sample.ondataavailable=event=>resolve(event.data);});
  sample.start();
  await new Promise(resolve=>setTimeout(resolve,1800));
  sample.stop();
  const bytes = new Uint8Array(await (await sampleData).arrayBuffer());
  const m = fixture.meetings.find(item=>item.id===selected);
  m.recordings = ['first.webm','resumed.webm'];
  m.lines = [{id:'passage',speaker:'示例',text:'短句',recording:'resumed.webm',recordingOffset:12,start:12.45,end:12.95}];
  api.audio = async(id,index)=>{if(id!==m.id || index!==1)throw Error('Wrong recording selected');return bytes;};
  await reload();
  await document.querySelector('.passage-time').onclick();
  const player = $('audio');
  if(player.hidden || $('recordings').value!=='1' || player.currentTime < 0.39)throw Error('Passage did not seek into resumed audio: '+player.currentTime);
  await new Promise(resolve=>setTimeout(resolve,850));
  if(!player.paused || player.currentTime < 0.89 || player.currentTime > 1.25)throw Error('Passage did not stop at the selected end: '+player.currentTime);
  // The primary action creates a distinct recording, even when viewing history.
  const previous=m.id;fixture.installed=false;await $('create').onclick();
  if(fixture.meetings.length!==1 || $('prepare').hidden)throw Error('Preparation allocated a meeting');
  await $('onlyAudio').onclick();
  if(selected===previous || fixture.meetings.length!==2 || !recorder)throw Error('New recording overwrote history');
  await new Promise(done=>setTimeout(done,160));
  api.stop=async()=>{};await finish();
  if(!player.hidden || player.hasAttribute('src'))throw Error('Playback survived a change of meeting');
  oscillator.stop();await audio.close();
 });
 const {checkEditing,checkOverlay}=require('./silver-journey.cjs');
 await checkEditing(page,output);
 await page.evaluate(async()=>{
   for(let i=0;i<48;i++){
     fixture.meetings.push({id:'old'+i,title:'历史归档 '+i,date:new Date(Date.UTC(2023,0,1)-i*86400000).toISOString(),lines:[],notes:'',recordings:[],duration:0});
   }
   await reload();
 });
 assert.equal(await page.locator('#meetings .meeting-row').count(),30);
 await page.keyboard.press('Control+f');assert.equal(await page.locator('#meetings .meeting-row').count(),50);
 await page.fill('#search','历史归档 47');assert.equal(await page.locator('#meetings .meeting-row').count(),1);
 await page.press('#search','Escape');assert.equal(await page.locator('#meetings .meeting-row').count(),30);
 const overlay=await browser.newPage({viewport:{width:352,height:80},colorScheme:'light'});
 await overlay.addInitScript(()=>{
   window.events=[];
   window.listening={
     drag:e=>events.push(e),open:()=>events.push('open'),end:()=>events.push('end'),
     pause:()=>{events.push('pause');updatePanel({text:'周五的联调我来负责。',duration:594,paused:document.body.dataset.paused!=='true',level:0});},
     onState:handler=>window.updatePanel=handler
   };
 });
 await overlay.goto(require('node:url').pathToFileURL(path.join(root,'apps/windows/src/overlay.html')).href);
 await checkOverlay(overlay,output);
 assert.deepEqual(errors,[]);console.log('PASS: onboarding, library and settings, layouts, microphone interruption with final audio flush, and a subsequent paused recording.');
 }finally{await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});

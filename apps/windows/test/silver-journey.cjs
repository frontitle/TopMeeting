const assert=require('node:assert/strict');
const path=require('node:path');

// The real renderer, selection API and MediaRecorder run over synthetic local
// audio. Recognition updates enter through the same subscribed IPC callback.
async function checkEditing(page, output) {
  await page.setViewportSize({width:1250,height:750});
  await page.emulateMedia({colorScheme:'light'});
  await page.evaluate(async()=>{
    const meeting={
      id:'sample',title:'产品与工程周会',date:'2026-11-20T09:00:00+08:00',duration:594,
      speakers:[{id:'chen',name:'陈晨'},{id:'lin',name:'林悦'},{id:'guest',name:'说话人 3'}],
      recordings:[],context:'',lines:[
        {id:'l1',speakerID:'lin',speaker:'林悦',start:492,end:506,text:'我们今天先把验收范围定下来。离线转写和说话人标记都要在会议室走一遍。'},
        {id:'l2',speakerID:'chen',speaker:'陈晨',start:514,end:530,text:'需要两次连调。周五的连调我来负责，完成以后发验收记录。'},
        {id:'l3',speakerID:'guest',speaker:'说话人 3',start:543,end:560,text:'我补充一个场景：两个人同时说话时，也要能回听各自的原话。'}
      ],
      notes:'## 决议\n先验证离线转写和说话人标记，再检查重叠发言。[08:12]\n\n## 待办\n- 陈晨在周五完成联调，提交验收记录。[08:34]'
    };
    fixture.meetings=[meeting,{...meeting,id:'previous',title:'设计评审',speakers:[{id:'other',name:'陈宁'}],lines:[],notes:''}];
    fixture.config={base:'http://localhost:1'};selected=meeting.id;await reload();
    const input=new AudioContext(),destination=input.createMediaStreamDestination();
    const osc=input.createOscillator();osc.connect(destination);osc.start();await input.resume();
    window.closeSample=async()=>{osc.stop();await input.close();};
    navigator.mediaDevices.getUserMedia=async()=>destination.stream.clone();
    api.summarize=async()=>{};api.start=async()=>{};api.overlay=async()=>{};api.chunk=async()=>{};api.stop=async()=>{};
    await begin(false);notice('');
  });
  await page.waitForSelector('#recordState:visible');
  assert.equal(await page.locator('#notes .source-time').count(),2);
  await page.screenshot({path:path.join(output,'meeting.png')});
  await page.click('#transcriptTitle');
  await page.locator('[data-line-id=l3] .speaker').click();
  await page.fill('#speakerQuery','陈');
  assert.deepEqual(await page.locator('#speakerOptions .option-name').allTextContents(),['陈晨','陈宁','添加「陈」为说话人']);
  await page.screenshot({path:path.join(output,'speaker-picker.png')});
  await page.locator('#speakerOptions button').filter({hasText:'陈宁'}).click();
  await page.waitForFunction(()=>document.querySelector('[data-line-id=l3] .speaker').textContent==='陈宁');
  await page.locator('[data-line-id=l3] .speaker').click();
  await page.fill('#speakerQuery','顾言');await page.press('#speakerQuery','Enter');
  await page.waitForFunction(()=>document.querySelector('[data-line-id=l3] .speaker').textContent==='顾言');
  await page.click('#follow');
  const selectLastWord=()=>page.evaluate(()=>{
    const field=document.querySelector('[data-line-id=l2] .line-text'),text=field.firstChild;
    const idx=text.textContent.lastIndexOf('连调'),r=new Range();
    field.focus();r.setStart(text,idx);r.setEnd(text,idx+2);
    getSelection().removeAllRanges();getSelection().addRange(r);
  });
  await selectLastWord();
  await page.waitForSelector('#correction:popover-open');
  await page.keyboard.press('F2');await page.locator('#correctedWord').fill('联调');
  const position=await page.locator('#correction').boundingBox();
  await page.evaluate(async()=>{
    const m=fixture.meetings[0];
    m.lines.push({id:'l4',start:582,end:586,speaker:'林悦',text:'周五下午一起验收。'});
    await meetingUpdated(m.id);
    m.lines.push({id:'l5',start:588,end:593,speaker:'顾言',text:'好，我把录音准备好。'});
    await Promise.all([meetingUpdated(m.id),meetingUpdated(m.id)]);
  });
  await page.waitForFunction(()=>document.querySelector('#latest').textContent.includes('2 条新发言'));
  assert.equal(await page.locator('.line').count(),3);
  assert.equal(await page.locator('#correctedWord').inputValue(),'联调');
  assert.deepEqual(await page.locator('#correction').boundingBox(),position);
  assert.equal(await page.evaluate(()=>recorder.state),'recording');
  await page.screenshot({path:path.join(output,'word-correction.png')});
  await page.press('#correctedWord','Enter');
  await page.waitForFunction(()=>fixture.meetings[0].lines[1].text==='需要两次连调。周五的联调我来负责，完成以后发验收记录。');
  await page.click('#latest');await page.waitForSelector('[data-line-id=l5]');
  assert.equal(await page.locator('#latest').isVisible(),false);
  await page.click('#pause');assert.equal(await page.locator('#recordState').textContent(),'已暂停');
  await page.click('#pause');assert.equal(await page.evaluate(()=>recorder.state),'recording');
  await page.emulateMedia({colorScheme:'dark'});await page.screenshot({path:path.join(output,'meeting-dark.png')});
  await page.setViewportSize({width:740,height:660});
  await page.locator('[data-pane="notes"]').last().click();
  await page.locator('#notes .source-time').first().click();
  assert.equal(await page.locator('[data-line-id=l1]:focus').count(),1);
  assert.ok(await page.locator('.transcript').isVisible());
  assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
  await page.screenshot({path:path.join(output,'meeting-narrow.png')});
  // Scroll back to an older paragraph, then open a citation for a paragraph
  // that arrived while the transcript was held. Both actions take one click.
  await page.evaluate(async()=>{
    const m=fixture.meetings[0];
    for(let i=0;i<24;i++)m.lines.push({id:'more'+i,speaker:'林悦',text:'确认第 '+(i+1)+' 项验收记录。',start:600+i*4,end:602+i*4});
    await meetingUpdated(m.id);
    if(transcriptFollow.holding(selected))await $('follow').onclick();
    document.querySelector('.transcript-scroll').scrollTop=4;
  });
  await page.waitForFunction(()=>document.querySelector('#follow').getAttribute('aria-pressed')==='false');
  await page.evaluate(async()=>{
    const m=fixture.meetings[0];m.lines.push({id:'new-source',speaker:'陈晨',text:'我来核对来源。',start:810,end:815});
    m.notes+='\n- 核对来源。[13:30]';await meetingUpdated(m.id);
  });
  await page.waitForFunction(()=>document.querySelector('#latest').textContent.includes('1 条新发言'));
  await page.locator('.workspace-switch [data-pane=notes]').click();
  await page.locator('.source-time').filter({hasText:'13:30'}).click();
  await page.waitForSelector('[data-line-id=new-source]:focus');
  await page.click('#follow');
  assert.equal(await page.locator('#follow').getAttribute('aria-pressed'),'true');
  await page.evaluate(async()=>{await finish();await closeSample();});
  await page.keyboard.press('Control+f');await page.waitForSelector('#library:visible');
  await page.fill('#search','设计');assert.equal(await page.locator('#meetings .meeting-row').count(),1);
  await page.press('#search','Escape');assert.equal(await page.locator('#archiveTools').isVisible(),false);
  assert.equal(await page.locator('#meetings .meeting-row').count(),2);
}

async function checkOverlay(panel,output) {
  await panel.evaluate(()=>{
    for(const text of ['甲'.repeat(65)+'乙','The engineers test punctuation, rhythm, and the last words in the sentence.','一起检查👩🏽‍💻🎙️'.repeat(15)+'结束🧑‍🚀']){
      window.updatePanel({text,duration:594,level:.08,speaker:'林悦'});
      const caption=document.querySelector('#caption'),visible=caption.textContent;
      if(!visible || !text.endsWith(visible) || caption.getAttribute('aria-label')!=='实时字幕，'+text)throw Error('Visible and accessible captions diverged');
      const units=Array.from(new Intl.Segmenter('zh',{granularity:'grapheme'}).segment(text),s=>s.index);
      if(!units.includes(text.length-visible.length))throw Error('A grapheme was cut');
      const range=new Range();range.selectNodeContents(caption.firstElementChild);
      if(range.getBoundingClientRect().right>caption.getBoundingClientRect().right+1)throw Error('The newest word is clipped');
    }
    for(let i=0;i<28;i++)window.updatePanel({text:'周五的联调我来负责。',duration:594,speaker:'陈晨',level:.035+(i%7)*.018,levelRevision:i});
  });
  assert.equal(await panel.locator('#speaker').innerText(),'陈晨');
  assert.ok(await panel.getByRole('button',{name:'展开主界面'}).isVisible());
  assert.equal(await panel.locator('body').getAttribute('data-sound'),'true');
  assert.equal(await panel.locator('body').evaluate(el=>getComputedStyle(el).animationPlayState),'running');
  const meta=await panel.locator('header').boundingBox(),caption=await panel.locator('#caption').boundingBox();
  assert.ok(caption.y>=meta.y+meta.height && caption.width>300);
  const png=await panel.screenshot({path:path.join(output,'listening.png'),omitBackground:true,scale:'css'});
  const pixels=await panel.evaluate(async bytes=>{
    const bitmap=await createImageBitmap(new Blob([Uint8Array.from(bytes)],{type:'image/png'}));
    const ctx=new OffscreenCanvas(bitmap.width,bitmap.height).getContext('2d');
    ctx.drawImage(bitmap,0,0);bitmap.close();
    const bounds=document.body.getBoundingClientRect();
    const x=Math.floor(bounds.x+bounds.width/2), y=Math.round(bounds.top);
    const pixelAt=(x,y)=>Array.from(ctx.getImageData(x,y,1,1).data);
    return {corner:pixelAt(0,0),outside:pixelAt(x,y-1),edge:pixelAt(x,y),inside:pixelAt(x,y+1)};
  },Array.from(png));
  assert.equal(pixels.corner[3],0);
  assert.equal(pixels.outside[3],0);
  assert.ok(pixels.edge[3]===255 && pixels.edge[0]<250);
  assert.deepEqual(pixels.inside,[255,255,255,255]);
  await panel.getByRole('button',{name:'暂停录音'}).click();
  await panel.waitForSelector('body[data-paused=true]');
  assert.equal(await panel.locator('body').getAttribute('data-sound'),'false');
  assert.equal(await panel.locator('#speaker').innerText(),'已暂停');
  await panel.screenshot({path:path.join(output,'listening-paused.png')});
  await panel.getByRole('button',{name:'继续录音'}).click();
  await panel.emulateMedia({reducedMotion:'reduce',colorScheme:'dark'});
  await panel.evaluate(()=>window.updatePanel({text:'收到，我来记录。',duration:598,level:.12,speaker:'林悦'}));
  assert.equal(await panel.locator('#wave i').first().evaluate(n=>getComputedStyle(n).transitionDuration),'0s');
  assert.equal(await panel.locator('body').evaluate(el=>getComputedStyle(el).animationName),'none');
  await panel.screenshot({path:path.join(output,'listening-reduced.png')});
  await panel.evaluate(()=>window.updatePanel({speaker:'韩宁',overlap:true,voices:[{name:'韩宁'},{name:'周敏'}],level:0,levelRevision:32}));
  assert.equal(await panel.locator('#speaker').textContent(),'韩宁、周敏');
  await panel.evaluate(()=>{
    for(let i=0;i<15;i++)window.updatePanel({speaker:'韩宁',level:.015,levelRevision:40+i});
  });
  assert.equal(await panel.locator('body').getAttribute('data-sound'),'false');
  await panel.mouse.move(80,22);await panel.mouse.down();await panel.mouse.move(110,25);await panel.mouse.up();
  assert.ok((await panel.evaluate(()=>window.events)).includes('move'));
  await panel.locator('#caption').dblclick();await panel.getByRole('button',{name:'展开主界面'}).click();await panel.locator('#end').click();
  assert.deepEqual((await panel.evaluate(()=>window.events)).filter(k=>['pause','open','end'].includes(k)),['pause','pause','open','open','end']);
}

module.exports={checkEditing,checkOverlay};

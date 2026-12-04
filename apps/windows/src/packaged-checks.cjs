const http = require('node:http');
const assert = require('node:assert/strict');

async function checkResume(win){
  const result=await win.webContents.executeJavaScript(`(async()=>{
    const initial=current(),id=initial.id;
    if($('resumeMeeting').hidden || $('meetingMenu').open)throw Error('No direct resume action');
    const [one,two]=await Promise.allSettled([api.start(id,false),api.start(id,false)]);
    if([one,two].filter(r=>r.status==='fulfilled').length!==1)throw Error('Two capture sessions started');
    await api.chunk(Uint8Array.of(4,5),0);
    await api.stop(3);await reload();
    const m=current();
    return {same:m.id===id && state.meetings.length===1,history:m.title===initial.title &&
      JSON.stringify(m.lines)===JSON.stringify(initial.lines) && m.recordings[0]===initial.recordings[0],
      offset:m.recordingOffsets[m.recordings[1]],previous:initial.duration,total:m.duration,
      first:[...await api.audio(id,0)],second:[...await api.audio(id,1)]};
  })()`);
  assert.ok(result.same && result.history);
  assert.equal(result.offset,result.previous);assert.equal(result.total,result.previous+3);
  assert.deepEqual(result.first,[1,2,3]);assert.deepEqual(result.second,[4,5]);
}

// Exercise the production IPC boundary and persisted bytes as well as the
// visible roster. Run on the smoke profile only, after any overlap job finishes.
async function checkTrashRoster(win, directory) {
  const {readFile}=require('node:fs/promises');
  const history=require('node:path').join(directory,'meetings.json');
  const run=fn=>win.webContents.executeJavaScript('('+fn.toString()+')()');
  await run(async()=>{
    const m=current();
    if(!m?.speakers?.length || !m.lines.length)throw Error('Missing roster fixture');
    await api.trash(m.id,true);
    $('trash').checked=true;await reload();
    $('people').click();
  });
  try{
    const deleted=await readFile(history),id=await run(()=>selected);
    assert.equal(await run(()=>document.querySelector('#peopleList .voice-name')?.textContent===current().speakers[0].name),true);
    assert.equal(await run(()=>$('peopleList').querySelectorAll('input').length),0);
    await assert.rejects(run(()=>api.nameSpeaker(current().id,current().speakers[0].id,'回收站改名')),/请先恢复会议/);
    await assert.rejects(run(()=>api.line(current().id,current().lines[0].id,{speaker:'回收站改名'})),/请先恢复会议/);
    await assert.rejects(run(()=>api.edit(current().id,{lines:[]})),/请先恢复会议/);
    assert.deepEqual(await readFile(history),deleted,'Read-only requests rewrote meeting history');
    const loaded=await run(async()=>JSON.stringify((await api.load()).meetings.find(m=>m.id===selected)));
    assert.deepEqual(JSON.parse(loaded),JSON.parse(deleted).find(m=>m.id===id));
  }finally{
    await run(async()=>{
      $('closePeople').click();await api.trash(selected,false);$('trash').checked=false;await reload();
      $('people').click();
      if(!$('peopleList').querySelector('input'))throw Error('Restoring lost roster editing');
      $('closePeople').click();
    });
  }
}

// Uses a separate smoke-test profile, a loopback model service and Chromium's fixture microphone.
async function checkWorkspace(win,speech,dataDirectory,installedModels) {
  const path=require('node:path');
  const ui=fn=>win.webContents.executeJavaScript('('+fn.toString()+')()');
  if (process.env.TOPMEETING_SMOKE_INSTALLED) {
    const update = await ui(() => api.updateStatus());
    assert.equal(update.phase, 'idle', 'Installed app must expose the updater');
    assert.equal(update.action, 'check');
  }
  speech.models=path.join(dataDirectory,'empty-model-library');
  await ui(async()=>{
    const real=navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
    let microphoneRequests=0;
    navigator.mediaDevices.getUserMedia=(opts)=>{microphoneRequests++;return real(opts);};
    if($('resumeMeeting').hidden)throw Error('Resume must be visible for a stopped recording');
    await $('resumeMeeting').onclick();
    if($('prepare').hidden || microphoneRequests || recorder)throw Error('Model guidance must precede microphone access');
    await $('onlyAudio').onclick();
    if(!recorder || node || microphoneRequests!==1)throw Error('Audio-only capture must record without the speech worklet');
    await new Promise(resolve=>setTimeout(resolve,750));
    await togglePause();await togglePause();await finish();
    if($('docHint').hidden)throw Error('Document suggestion missing after recording');
    $('connectDocs').click();
    if(!$('dialog').open || $('docsPane').hidden || $('service').options.length!==5)throw Error('Document setup unavailable');
    $('close').click();$('hideDocHint').click();
    await reload();if(!$('docHint').hidden)throw Error('Dismissal lost');
    $('settings').click();if(!$('dialog').open)throw Error('Settings unavailable');$('close').click();
    const saved=current();if(saved.lines.length!==1 || saved.recordings.length!==2)throw Error('Audio-only changed the transcript');
  });

  const beforeRetry=await ui(async()=>{
    const m=current();
    await api.start(m.id,false);
    await api.chunk(Uint8Array.of(1,2,3),0);
    return m.duration;
  });
  const fs=require('node:fs/promises'),history=path.join(dataDirectory,'meetings.json');
  await fs.rename(history,history+'.test');
  try{
    await assert.rejects(ui(()=>api.stop(7)),/会议文件/);
  }finally{await fs.rename(history+'.test',history);}
  await ui(()=>api.stop(7));
  const retried=await ui(async()=>{await reload();return current().duration;});
  assert.equal(retried,beforeRetry+7,'Retrying persistence must count the recording exactly once');

  speech.models=installedModels;
  await ui(async()=>{
    await $('models').onclick();
    if(modelPhase!=='ready' || recorder)throw Error('Model setup started recording without a click');
    await requestRecording();
    if(!recorder || !context)throw Error('Local capture did not start');
    await new Promise(resolve=>setTimeout(resolve,20000));
  });
  const panel=require('electron').BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/overlay.html'));
  assert.ok(panel?.isAlwaysOnTop(),'Floating listening panel missing');
  // Exercise the same focus transition as switching away from the main window.
  win.show();
  win.focus();
  win.minimize();
  for(let i=0;i<50 && (!win.isMinimized() || !panel.isVisible());i++){
    await new Promise(resolve=>setTimeout(resolve,100));
  }
  assert.ok(win.isMinimized() && panel.isVisible(),'Minimizing must reveal the listening panel');
  // Some window managers deliver the preceding show/focus notification late.
  win.emit('focus');
  assert.ok(panel.isVisible(),'A stale focus event hid the active listening controls');
  async function pressPause(expected){
    await panel.webContents.executeJavaScript("document.querySelector('#pause').click()");
    for(let i=0;i<30;i++){
      if(await win.webContents.executeJavaScript('paused')===expected)return;
      await new Promise(resolve=>setTimeout(resolve,100));
    }
    throw Error('Overlay pause/resume did not reach recording controls');
  }
  await pressPause(true);await pressPause(false);
  await panel.webContents.executeJavaScript("document.body.dispatchEvent(new MouseEvent('dblclick',{bubbles:true}))");
  // The overlay sends a one-way IPC message before the native window changes visibility.
  for(let i=0;i<50 && (win.isMinimized() || !win.isVisible() || panel.isVisible());i++){
    await new Promise(resolve=>setTimeout(resolve,100));
  }
  assert.ok(!win.isMinimized() && win.isVisible(),'Double-click did not open the main window');
  assert.ok(!panel.isVisible(),'Foreground main should own the listening controls');
  await ui(async()=>{await $('pause').onclick();if(!paused)throw Error('Inline pause failed');await $('record').onclick();});
  for(let i=0;i<150 && await win.webContents.executeJavaScript('!!recorder || busy');i++){
    await new Promise(resolve=>setTimeout(resolve,100));
  }
  assert.ok(!panel.isVisible(),'Ending the paused recording should close the listening panel');
  await ui(async()=>{
    const saved=(await api.load()).meetings[0];
    if(!saved.lines.some(line=>Number.isFinite(line.start)&&line.text))throw Error('Missing local transcript');
    $('people').click();
    if(!$('peopleList').querySelector('input'))throw Error('Speaker roster unavailable');
    $('closePeople').click();
    await api.addLine(saved.id);
    const last=(await api.load()).meetings[0].lines.at(-1);
    await api.line(saved.id,last.id,{text:'测试修订',speaker:'测试'});
    await api.line(saved.id,last.id,{remove:true});
    await reload();
    $('search').value='Synthetic';$('search').dispatchEvent(new Event('input'));
    if(!$('meetings').children.length)throw Error('Search lost the selected meeting');
    $('search').value='';render();
  });

  // Wait for the actual separately packaged WebM decoder and speech worker.
  // Some source fixtures contain no overlapping speech. A saved empty review
  // is proof of a completed run and is distinct from a crashed worker.
  await ui(async()=>{
    const id=current().id, deadline=Date.now()+75000;
    while(Date.now()<deadline){
      const snapshot=await api.load(),meeting=snapshot.meetings.find(item=>item.id===id);
      const review=snapshot.reviews[id],file=meeting.recordings.at(-1);
      if(review?.phase==='failed')throw Error(review.message);
      if(review?.phase==='done' && meeting.overlapReviews?.[file]?.duration>0){
        for(const passage of meeting.overlapPassages || [])for(const [index] of passage.tracks.entries()){
          const bytes=await api.trackAudio(id,passage.id,index);
          if(String.fromCharCode(...bytes.slice(0,4))!=='fLaC')throw Error('Packaged review audio is unavailable');
        }
        return;
      }
      await new Promise(done=>setTimeout(done,200));
    }
    throw Error('Packaged local review did not finish');
  });

  await checkTrashRoster(win,dataDirectory);

  let submissions=0, route, payload;
  const agentNotes='# 设计复盘\n\n| 观察 | 信号 |\n| --- | --- |\n| 回复 | 保留完整段落。 |\n\n';
  const server=http.createServer(async(req,res)=>{
    submissions++;
    if(submissions>1){res.writeHead(503);res.end();return;}
    route=req.url;
    const chunks=[];
    for await(const chunk of req)chunks.push(chunk);
    payload=JSON.parse(Buffer.concat(chunks).toString());
    res.writeHead(200,{'Content-Type':'text/event-stream'});
    res.end('data: '+JSON.stringify({choices:[{delta:{content:agentNotes}}]})+'\n\ndata: [DONE]\n\n');
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  try {
    const base='http://127.0.0.1:'+server.address().port;
    await win.webContents.executeJavaScript(`(async()=>{
      await api.settings({kind:'compatible',base:${JSON.stringify(base)},model:'fixture',token:'synthetic',language:'zh'});
      await reload();await requestNotes();await requestNotes();
      if(current().notes!==${JSON.stringify(agentNotes)})throw Error('Agent document changed during save');
      if((await api.load()).config.token)throw Error('Credential exposed');
    })()`);
    assert.equal(submissions,1,'Repeated summary consumed a second model call');
    assert.equal(route,'/v1/chat/completions');
    assert.deepEqual(payload.messages.map(message=>message.role),['user']);
    const {dialog}=require('electron');
    const saveDialog=dialog.showSaveDialog, exported=path.join(dataDirectory,'smoke.md');
    try{
      dialog.showSaveDialog=async()=>({filePath:exported,canceled:false});
      await ui(async()=>{await $('export').onclick();});
      assert.ok((await require('node:fs/promises').readFile(exported,'utf8')).includes('保留完整段落'));
    }finally{dialog.showSaveDialog=saveDialog;}
    await ui(async()=>{
      await api.edit(selected,{title:'Revised synthetic meeting'});
      let rejected=false;
      try{await api.summarize(selected);}catch{rejected=true;}
      await reload();
      if(!rejected || !current().notes.includes('保留完整段落'))throw Error('Failed summary replaced existing notes');
    });
  } finally {server.close();}
}
module.exports={checkWorkspace,checkTrashRoster,checkResume};

const {app,BrowserWindow,ipcMain,session,safeStorage,dialog,nativeTheme}=require('electron');
const fs=require('node:fs/promises'),path=require('node:path'),os=require('node:os'),crypto=require('node:crypto');
const {pathToFileURL}=require('node:url');
const {LocalSpeech}=require('./local-speech.cjs');
const {listeningPanel}=require('./overlay.cjs');
const {EncryptedSettings}=require('./encrypted-settings.cjs');
const {MeetingFile}=require('./meeting-file.cjs');
const {MeetingPurge}=require('./meeting-purge.cjs');
const {OverlapReview,applyContextIdentity}=require('./overlap-review.cjs');
const {RecordingFile}=require('./recording-file.cjs');
const {DocumentStore}=require('./document-store.cjs');
const {endpoint,transcriptText}=require('./domain.cjs');
const {MeetingSummaries}=require('./meeting-summaries.cjs');
const {Participants,nameOf}=require('./participants.cjs');
const {splitLines,planSplit,splitResult,applySplit,manualSplit,undoSplit}=require('./speaker-split.cjs');
const smoke=process.argv.includes('--smoke-test');
if(smoke && process.env.TOPMEETING_SMOKE_FIXTURE){
  app.commandLine.appendSwitch('use-fake-device-for-media-stream');
  app.commandLine.appendSwitch('use-fake-ui-for-media-stream');
  app.commandLine.appendSwitch('use-file-for-fake-audio-capture',process.env.TOPMEETING_SMOKE_FIXTURE);
}
if(smoke) app.setPath('userData',path.join(os.tmpdir(),'topmeeting-smoke-'+crypto.randomUUID()));
let reviews,speech,overlay,documents,summaries,participants,root,win,active=null,meetings=[],config={},inFlight=new Map(),meetingFile;
const ui=pathToFileURL(path.join(__dirname,'index.html')).href;
function persist(){return meetingFile.save(meetings);}
function meeting(id){const m=meetings.find(m=>m.id===id);if(!m)throw new Error('会议不存在');return m;}
function editableMeeting(id){
  const m=meeting(id);
  if(m.deletedAt)throw new Error('请先恢复会议，再进行修改');
  return m;
}
function bind(name,handler){ipcMain.handle(name,async(event,...args)=>{if(event.sender!==win.webContents || event.senderFrame!==win.webContents.mainFrame || event.senderFrame.url!==ui)throw new Error('Invalid caller');return handler(...args);});}
function publicConfig(){
  const {kind,base,model,language,token}=config;
  return {kind,base,model,language,hasToken:!!token};
}
const primaryInstance=app.requestSingleInstanceLock();
if(!primaryInstance) app.quit();
app.on('second-instance',()=>{
  if(win){if(win.isMinimized())win.restore();win.show();win.focus();}
});
if(primaryInstance) app.whenReady().then(async()=>{
 root=app.getPath('userData'); await fs.mkdir(root,{recursive:true});await fs.mkdir(path.join(root,'audio'),{recursive:true});
 meetingFile=new MeetingFile(root);
 meetings=await meetingFile.load();
 const startupNotices=[];
 participants=new Participants(root);
 try{await participants.load();}catch{startupNotices.push('常用人员资料无法读取，原件已保留。');}
 try{await participants.loadProfiles();}catch{startupNotices.push('本机声纹资料暂不可用，仍可查看会议记录。');}
 for(const m of meetings)participants.apply(m);
 const modelSettings=new EncryptedSettings(path.join(root,'credentials.bin'),safeStorage);
 try{config=await modelSettings.load();}
 catch{startupNotices.push('模型凭据暂不可用，可在设置中重新绑定。');}

 session.defaultSession.setPermissionRequestHandler((contents,permission,callback,details)=>callback(contents===win?.webContents && details.requestingUrl===ui && permission==='media' && !details.mediaTypes?.includes('video')));
 session.defaultSession.setPermissionCheckHandler((contents,permission)=>contents===win?.webContents && contents.getURL()===ui && permission==='media');
 nativeTheme.themeSource='light';
 win=new BrowserWindow({
   width:1400,height:920,minWidth:680,minHeight:680,show:!smoke,backgroundColor:'#f8f9fc',
   titleBarStyle:'hidden',titleBarOverlay:{height:40,...(process.platform==='darwin'?{}:{color:'#00000000'})},
   icon:path.join(__dirname,'logo.png'),webPreferences:{preload:path.join(__dirname,'preload.cjs'),nodeIntegration:false,contextIsolation:true,sandbox:true}
 });
 win.setMenuBarVisibility(false);win.webContents.setWindowOpenHandler(()=>({action:'deny'}));win.webContents.on('will-navigate',e=>e.preventDefault());
 let closing=false, flushing=false, installingUpdate=false;
 win.on('close',event=>{
   if(closing)return;
   event.preventDefault();
   if(active || inFlight.size || reviews?.jobs.size || summaries?.jobs.size || participants.writes){
     dialog.showMessageBox(win,{message:'请先结束录音，等待本地复核和保存完成后再退出。',buttons:['知道了']});
     return;
   }
   if(flushing)return;
   flushing=true;
   const close=()=>{closing=true;win.close();};
   persist().then(close).catch(async error=>{
     const result=await dialog.showMessageBox(win,{type:'error',message:'最新修改未能保存',
       detail:error.message,buttons:['返回会议','放弃未保存修改并退出'],defaultId:0,cancelId:0});
     if(result.response===1)close();
   }).finally(()=>{flushing=false;});
 });
 overlay=listeningPanel(win);
 win.on('closed',()=>overlay.destroy());
 documents=new DocumentStore(root,meeting,persist,id=>win.webContents.send('meeting-updated',id));
 try{await documents.load();}catch{startupNotices.push("文档账号暂不可用，可在设置中重新绑定。");}
 speech=new LocalSpeech(process.resourcesPath,root,event=>{
   if(event.type==='modelProgress'){win.webContents.send('model-progress',event.count,event.total);return;}
   if(!active) return;
   if(event.type==='error' || event.type==='warning') win.webContents.send('speech-error',event.message);
   if(event.type==='roster' || event.type==='attribution'){
     const m=meeting(active.id);
     if(event.type==='roster'){
       m.speakers=[...event.speakers,...(m.speakers||[]).filter(p=>p.localSplit)];
       participants.apply(m);
     }else{
       const row=m.lines.find(line=>line.recording===active.file && line.start===event.start);
       if(!row || row.speakerLocked)return;
       delete row.personID;
       Object.assign(row,{speaker:event.speaker,speakerID:event.speakerID,voices:event.voices,overlap:event.overlap});
       participants.apply({...m,lines:[row],overlapPassages:[]});
       if(active.hudFinalStart===row.start)overlay.update({speaker:row.speaker,voices:row.voices||[],overlap:!!row.overlap});
     }
     persist().then(()=>win.webContents.send('meeting-updated',m.id)).catch(error=>win.webContents.send('speech-error',error.message));
   }
   if(event.type==='partial'||event.type==='final'){
     const m=meeting(active.id);
     const display=voice=>m.speakers?.find(p=>p.id===voice.id)?.name || voice.name;
     active.hudFinalStart=event.type==='final'?event.start:undefined;
     overlay.update({text:event.text,speaker:display({id:event.speakerID,name:event.speaker}),
       voices:(event.voices||[]).map(v=>({...v,name:display(v)})),overlap:!!event.overlap});
     if(event.type==='final'){
       m.lines.push({id:crypto.randomUUID(),text:event.text,recording:active.file,recordingOffset:active.offset,speaker:event.speaker,speakerID:event.speakerID,voices:event.voices,overlap:event.overlap,start:event.start,end:event.end});
       participants.apply({...m,lines:[m.lines.at(-1)],overlapPassages:[]});
       persist().then(()=>win.webContents.send('meeting-updated',m.id)).catch(error=>win.webContents.send('speech-error',error.message));
     }
   }
 });
 if(smoke && process.env.TOPMEETING_SMOKE_MODELS)speech.models=process.env.TOPMEETING_SMOKE_MODELS;
 reviews=new OverlapReview(root,speech,persist,id=>win.webContents.send('meeting-updated',id));
 try{await reviews.initialize(meetings);}catch{startupNotices.push('分轨暂存区不可用，会议原音仍可使用。');}
 const purge=new MeetingPurge(root,meetingFile,reviews);
 try{await purge.resume(meetings);}catch{startupNotices.push('上次彻底删除的文件清理待重试。');}
 summaries=new MeetingSummaries(
   summary=>meetingFile.save(meetings,summary),
   event=>{if(!win.isDestroyed())win.webContents.send('summary-delta',event);}
 );
 bind('load',()=>({meetings:meetings.map(m=>participants.view(m)),config:publicConfig(),accounts:documents.public(),reviews:Object.fromEntries(reviews.status),summaries:Object.fromEntries(summaries.status)}));
 bind('participants',()=>participants.list(meetings));
 bind('create-participant',name=>participants.create(name));
 bind('favorite-participant',(id,favorite)=>participants.edit(meetings,id,{favorite}));
 async function changeParticipants(change){
   if(active || inFlight.size)throw Error('请在录音或人员操作结束后修改常用人员');
   const work=change();
   inFlight.set('participants',work);
   try{
     const id=await work;
     for(const m of meetings)participants.apply(m);
     return id;
   }finally{inFlight.delete('participants');}
 }
 bind('rename-participant',(id,name)=>changeParticipants(()=>participants.edit(meetings,id,{name:nameOf(name)})));
 bind('merge-participants',(source,target)=>changeParticipants(()=>participants.merge(meetings,source,target)));
 const splitPreviews=new Map();
 async function splitOperation(id,operation){
   const m=editableMeeting(id);
   if(active || inFlight.has(id) || inFlight.has('participants') || reviews.jobs.has(id))throw new Error('请在录音和本地复核结束后操作。');
   const work=Promise.resolve().then(()=>operation(m));
   inFlight.set(id,work);
   try{return await work;}finally{inFlight.delete(id);}
 }
 bind('split-lines',id=>splitLines(editableMeeting(id)));
 bind('preview-split',(id,selection)=>splitOperation(id,async m=>{
   splitPreviews.delete(id);
   const plan=planSplit(m,selection);
   const paths=m.recordings.map(file=>path.join(root,'audio',file));
   const rows=splitResult(plan,await speech.compareSpeakers({...plan.request,paths}));
   const token=crypto.randomUUID();
   splitPreviews.set(id,{token,selection,stamp:plan.stamp,rows});
   return {token,rows};
 }));
 bind('apply-split',(id,token,lines,name)=>splitOperation(id,async m=>{
   const preview=splitPreviews.get(id);
   if(!preview || preview.token!==token)throw new Error('请先重新比对声纹。');
   await applySplit(m,preview,lines,name,persist);participants.apply(m);
   splitPreviews.delete(id);
 }));
 bind('undo-split',id=>splitOperation(id,async m=>{await undoSplit(m,persist);participants.apply(m);splitPreviews.delete(id);}));
 bind('manual-split',(id,source,line,target,name)=>splitOperation(id,async m=>{
   await manualSplit(m,source,line,target,name,persist);splitPreviews.delete(id);
 }));
 bind('cancel-overlap',id=>reviews.cancel(id));
 bind('review-overlap',id=>{
   if(active?.id===id || inFlight.has(id))throw new Error('请先结束当前操作');
   return reviews.run(meeting(id));
 });
 function trackFor(id,passageID,index){
   const m=meeting(id), row=m.overlapPassages?.find(p=>p.id===passageID);
   if(!row || !Number.isInteger(index) || !row.tracks?.[index])throw new Error('分轨已变化，请重新选择');
   return row.tracks[index];
 }
 bind('dismiss-passage',async(id,passageID)=>{
   const m=meeting(id);
   if(m.deletedAt || reviews.jobs.has(id))throw new Error('请等待复核完成后修改');
   await reviews.dismiss(m,passageID);
 });
 bind('track-audio',(id,passageID,index)=>reviews.read(trackFor(id,passageID,index)));
 bind('label-overlap-pair',(id,passageID,names)=>reviews.labelPair(meeting(id),passageID,names));
 bind('edit-track',async(id,passageID,index,patch)=>{
   const m=meeting(id),before=trackFor(id,passageID,index),track={...before};
   if(m.deletedAt || reviews.jobs.has(id))throw new Error('请等待复核完成后修改');
   const passage=m.overlapPassages.find(p=>p.id===passageID);
   const shown=track.textConfirmed?track.text:passage.draft?(track.timelineText??track.text):track.text;
   if(typeof patch.expectedText==='string' && shown!==patch.expectedText)throw new Error('这段实录已有更新，请重新选词。');
   if(typeof patch.text==='string' || patch.confirm===true){
     const text=(patch.text??shown??'').trim();
     if(!text || text.length>100000)throw new Error('请填写有效的分轨文字');
     track.originalText??=track.text;track.text=text;track.textConfirmed=true;delete track.excluded;
   }
   if(typeof patch.speaker==='string'){
     const label=patch.speaker.trim();
     if(!label || label.length>60)throw new Error('请填写有效的姓名');
     const target=patch.personID?await participants.remember(meetings,patch.personID):null;
     track.label=target?.name||label;
     track.speakerID=target?(m.speakers||[]).find(person=>person.personID===target.id)?.id||null:null;
     track.personID=target?.id || crypto.randomUUID();
     track.nameConfirmed=true;track.contextMatched=false;
   }
   if(patch.exclude===true)track.excluded=true;
   if(trackFor(id,passageID,index)!==before || reviews.jobs.has(id))throw new Error('分轨已更新，请重新选择');
   passage.tracks[index]=track;
   if(typeof patch.speaker==='string')participants.apply(m);
   try{await persist();}catch(error){
     if(passage.tracks[index]===track)passage.tracks[index]=before;
     throw error;
   }
 });
 bind('check-models',()=>speech.check());
 bind('install-models',()=>speech.install());
 bind('bind-account',(id,settings)=>documents.bind(id,settings));
 bind('configure-account',(id,action)=>documents.configure(id,action));
 bind('open-document',(id,provider)=>documents.open(id,provider));
 bind('recover-document',(id,provider,url,retry)=>documents.recover(id,provider,url,retry));
 bind('overlay-state',(paused,duration,level)=>{
   if(!active)return;
   const state={paused:!!paused,duration:Number(duration)||0};
   if(paused)state.level=0;
   else if(!active.local && Number.isFinite(level))state.level=Math.max(0,Math.min(1,level));
   overlay.update(state);
 });
 bind('pcm',async samples=>{
   if(!active?.local || !(samples instanceof Float32Array) || !samples.length || samples.length>16000)throw new Error('无效的麦克风音频块');
   let power=0;for(const value of samples)power+=value*value;
   overlay.update({level:Math.sqrt(power/samples.length)});
   await speech.command('audio',{pcm:Buffer.from(samples.buffer,samples.byteOffset,samples.byteLength).toString('base64')},'ack');
 });
 async function renameIdentity(m,source,name,personID){
   if(active && active.id!==m.id)throw new Error('正在处理其他会议');
   if(inFlight.has(m.id) || inFlight.has('participants'))throw new Error('会议正在使用中');
   const work=changeSpeaker(m,source,name,personID);
   inFlight.set(m.id,work);
   try{await work;}finally{inFlight.delete(m.id);}
 }
 async function changeSpeaker(m,source,name,personID){
   const entry=m.speakers?.find(p=>p.id===source);
   const oldKey=participants.canonical(participants.speakerKey(m,source,entry?.named));
   const target=personID?await participants.remember(meetings,personID):null;
   if(target){name=target.name;if(target.id===oldKey)return;}
   const registered=participants.list(meetings).some(p=>p.id===oldKey);
   if(entry?.localSplit || (!active && registered && !target && (entry?.named || participants.profiles.has(source)))){
     if(target)await participants.link(meetings,oldKey,target.id);
     else if(registered)await participants.edit(meetings,oldKey,{name});
     if(entry)entry.name=name;
     for(const row of m.lines){
       if(row.speakerID===source)row.speaker=name;
       for(const v of row.voices||[])if(v.id===source)v.name=name;
     }
     for(const item of meetings)participants.apply(item);
     return;
   }
   const update=await speech.name(m,source,name,target?.id);
   if(target && oldKey!==target.id)await participants.link(meetings,oldKey,target.id);
   else if(!target && Object.hasOwn(participants.data.people,oldKey))await participants.edit(meetings,oldKey,{name});
   participants.updateProfiles(update,m.id);
   function canonical(identity){
     let key=identity;const seen=new Set();
     while(update.mappings?.[key] && !seen.has(key)){seen.add(key);key=update.mappings[key];}
     return key;
   }
   const profiles=new Set(update.profiles?.map(p=>p.id));
   function relabel(people){
     const unique=new Map();
     for(const person of people||[]){
       const id=canonical(person.id);
       unique.set(id,{...person,id,name:update.names?.[id]||person.name,named:profiles.has(id)});
     }
     return [...unique.values()];
   }
   m.speakers=relabel(m.speakers);
   for(const action of m.speakerSplits||[]){
     action.target=canonical(action.target);
     for(const before of Object.values(action.before)){
       before.speakerID=canonical(before.speakerID);
       if(before.voices)before.voices=relabel(before.voices);
       if(update.names?.[before.speakerID])before.speaker=update.names[before.speakerID];
     }
   }
   for(const passage of m.overlapPassages||[])for(const track of passage.tracks||[]){
     if(track.speakerID)track.speakerID=canonical(track.speakerID);
   }
   for(const row of m.lines){
     if(row.voices)row.voices=relabel(row.voices);
     const key=canonical(row.speakerID);
     if(key && update.names?.[key]){row.speakerID=key;row.speaker=update.names[key];row.namedIdentity=profiles.has(key);}
   }
   for(const item of meetings)participants.apply(item);
 }
 bind('name-speaker',async(id,source,name,personID)=>{
   const m=editableMeeting(id),clean=nameOf(name);
   if(!m.speakers?.some(p=>p.id===source))throw new Error('说话人或姓名无效');
   await renameIdentity(m,source,clean,personID);await persist();return m;
 });
 bind('line',async(id,lineId,patch)=>{
   const m=editableMeeting(id),line=m.lines.find(l=>l.id===lineId);
   if(inFlight.has(id))throw new Error('会议正在使用中');
   if(!line)throw new Error('实录已变化');
   if(patch.remove)m.lines=m.lines.filter(l=>l.id!==lineId);
   else if(typeof patch.text==='string'){
     if(typeof patch.expectedText==='string' && patch.expectedText!==line.text)throw new Error('这段实录已有更新，请重新选词。');
     line.text=patch.text.slice(0,100000);line.textEdited=true;
   }
   else if(typeof patch.speaker==='string'){
     const name=nameOf(patch.speaker);
     const source=patch.speakerID || line.speakerID;
     if(source && source!==line.speakerID && !line.voices?.some(voice=>voice.id===source))throw new Error('说话人已更新，请重新选择');
     if(source && source!=='unknown'){
       await renameIdentity(m,source,name,patch.personID);
     }else{
       if(patch.personID){
         const target=await participants.remember(meetings,patch.personID);
         line.speaker=target.name;line.personID=target.id;
       }else{
         if(line.speaker!==name || !line.personID)line.personID=crypto.randomUUID();
         line.speaker=name;
       }
     }
     line.speakerLocked=true;
     participants.apply(m);
   }
   if(patch.remove || typeof patch.speaker==='string')for(const passage of m.overlapPassages||[])applyContextIdentity(m,passage);
   await persist();return m;
 });
 bind('add-line',async id=>{
   if(inFlight.has(id))throw new Error('会议正在使用中');
   const m=editableMeeting(id);m.lines.push({id:crypto.randomUUID(),speaker:'未标记',text:''});await persist();
 });
 bind('create',async()=>{if(active)throw new Error('请先结束录音');const m={id:crypto.randomUUID(),title:'新会议',date:new Date().toISOString(),lines:[],notes:'',context:'',duration:0,recordings:[]};meetings.unshift(m);await persist();return m;});
 bind('edit',async(id,patch)=>{
   const m=editableMeeting(id);
   if(inFlight.has(id))throw new Error('正在处理，请稍后修改');
   const changes={};
   if(typeof patch.title==='string')changes.title=patch.title.slice(0,20000);
   if(Object.hasOwn(patch,'project')){
     if(typeof patch.project!=='string' || [...patch.project.trim()].length>60)throw Error('项目名称最多 60 个字');
     changes.project=patch.project.trim();
   }
   if(Array.isArray(patch.lines)){
     if(patch.lines.length>100000)throw new Error('实录过长');
     changes.lines=patch.lines.map(l=>({id:typeof l.id==='string'?l.id:crypto.randomUUID(),speaker:String(l.speaker||'未标记').slice(0,100),text:String(l.text||'').slice(0,100000)}));
   }
   Object.assign(m,changes);
   participants.apply(m);await persist();return m;
 });
 bind('trash',async(id,deleted)=>{
   if(active?.id===id || inFlight.has(id) || inFlight.has('participants') || reviews.jobs.has(id) || summaries.jobs.has(id))throw new Error('会议正在使用中');
   const m=meeting(id);
   if(typeof deleted!=='boolean')throw new Error('无效的会议状态');
   if(Boolean(m.deletedAt)===deleted)return;
   const update={meeting:m,deletedAt:deleted?new Date().toISOString():null};
   if(!deleted){
     const restored=structuredClone(m);
     restored.deletedAt=null;
     participants.apply(restored);
     for(const key of ['lines','speakers','overlapPassages'])if(key in restored)update[key]=restored[key];
   }
   const work=meetingFile.save(meetings,update);
   inFlight.set(id,work);
   try{await work;}finally{inFlight.delete(id);}
 });
 bind('erase',async id=>{
   const m=meeting(id);
   if(!m.deletedAt || active?.id===id || reviews.jobs.has(id) || inFlight.has(id) || summaries.jobs.has(id))throw new Error('会议正在使用中');
   const {response}=await dialog.showMessageBox(win,{type:'warning',message:'彻底删除这场会议？',
     detail:'会议实录、原始录音和分轨录音将一并删除。',buttons:['取消','彻底删除'],defaultId:0,cancelId:0});
   if(response!==1)return false;
   await purge.erase(m,meetings,persist);
   splitPreviews.delete(id);
   summaries.status.delete(id);
   return true;
 });
 bind('settings',async next=>{
   if(active||inFlight.size||summaries.jobs.size)throw new Error('请在会议处理结束后修改设置');
   const updated={};
   for(const key of ['kind','base','model','language'])updated[key]=String(next[key]||'').trim();
   endpoint(updated.base,'chat/completions');
   if(!updated.model)throw new Error('请填写模型或 Agent');
   updated.token=next.token||config.token||'';
   await modelSettings.save(updated);config=updated;return publicConfig();
 });
 bind('record-start',async(id,local=true)=>{
   if(installingUpdate||active||inFlight.size)throw new Error('会议正在使用中');
   const m=editableMeeting(id),file=crypto.randomUUID()+'.webm';
   const capturing={id,file,offset:m.duration,local:local!==false,audio:new RecordingFile(path.join(root,'audio',file))};
   active=capturing;
   try {
     if(capturing.local) await speech.start(m);
     await fs.writeFile(path.join(root,'audio',file),'');
     m.recordings.push(file);(m.recordingOffsets??={})[file]=capturing.offset;await persist();
     await overlay.show(m.duration,!capturing.local);
     summaries.resume(id);
     documents.start(id).catch(error=>win.webContents.send('speech-error',error.message));
   }catch(error){
     active=null;speech.child?.kill();overlay.hide();
     if(m.recordings.includes(file)){
       m.recordings=m.recordings.filter(existing=>existing!==file);
       delete m.recordingOffsets[file];
       await persist();
     }
     await fs.rm(path.join(root,'audio',file),{force:true});
     throw error;
   }
 });
 bind('record-chunk',async(bytes,offset)=>{
   if(!active || active.ending)throw new Error('没有正在进行的录音');
   await active.audio.write(bytes,offset);
 });
 bind('record-stop',async duration=>{
   if(!active)return;
   const capture=active,m=meeting(capture.id);
   if(!capture.ending){
     capture.ending=(async()=>{
       let warning;
       try{
         if(capture.local && speech.child)await speech.command('finish',{},'finished');
       }catch(error){warning=error.message;}
       m.duration+=Math.max(0,Math.min(Number(duration)||0,86400));
       overlay.hide();
       return warning;
     })();
   }
   const warning=await capture.ending;
   await persist();
   if(active===capture){
     active=null;
     const review=capture.local && capture.audio.offset>0 ? reviews.run(m,capture.file).catch(()=>{}) : undefined;
     if(config.base && config.model){
       // A quick resume can leave another sealed take in the review queue.
       // Finalize the latest transcript only after this take has been reviewed.
       Promise.resolve(review).then(()=>{
         if(active?.id!==m.id && !m.deletedAt && transcriptText(m).trim())return summarize(m.id);
       }).catch(()=>{});
     }
   }
   return warning;
 });
 function summarize(id){
   const m=editableMeeting(id),live=active?.id===id;
   if(!config.base || !config.model)throw new Error('请先在设置中连接总结模型');
   return summaries.run(m,config,{live,prepare:async()=>{
     if(!live)await reviews.jobs.get(id)?.catch(()=>{});
     await inFlight.get(id)?.catch(()=>{});
   }});
 }
 bind('summarize',summarize);
 bind('audio',async(id,index)=>{const m=meeting(id);if(active?.id===id)throw new Error('请先结束录音');const file=m.recordings[index];if(!file)throw new Error('录音不存在');return new Uint8Array(await fs.readFile(path.join(root,'audio',file)));});
 bind('export',async id=>{
   const m=meeting(id);
   const result=await dialog.showSaveDialog(win,{defaultPath:'meeting.md',filters:[{name:'Markdown',extensions:['md']}]});
   if(result.canceled)return;
   const parts=['# '+m.title,m.notes,'## 实录',transcriptText(m).split('\n').join('\n\n')];
   await fs.writeFile(result.filePath,parts.filter(Boolean).join('\n\n'));
 });
 const installed=app.isPackaged && require('node:fs').existsSync(path.join(path.dirname(process.execPath),'Uninstall TopMeeting.exe'));
 const updates=installed && require('./updates.cjs').desktopUpdates({
   version:app.getVersion(),updater:require('electron-updater').autoUpdater,
   notify:state=>{if(!win.isDestroyed())win.webContents.send('update-status',state);},
   prepareInstall:async()=>{
     if(active||inFlight.size||reviews.jobs.size||summaries.jobs.size||participants.writes||documents.busy||documents.pending.size||flushing){
       await dialog.showMessageBox(win,{message:'会议处理结束后即可安装更新。'});return false;
     }
     installingUpdate=true;await persist();closing=true;return true;
   },
   releaseInstall:()=>{if(installingUpdate){installingUpdate=false;closing=false;}}
 });
 const portable={phase:'portable',version:app.getVersion()};
 bind('update-status',()=>updates?updates.status():portable);
 bind('update-action',action=>updates?updates.perform(action):portable);
 await win.loadFile(path.join(__dirname,'index.html'));
 if(updates && !smoke)setTimeout(()=>updates.status().phase==='idle' && updates.perform('check'),15000).unref();
 if(meetingFile.recovered)startupNotices.push('已从上一份快照恢复会议，原件保存在本机。');
 if(startupNotices.length)win.webContents.send('speech-error',startupNotices.join(' '));
 if(smoke){const result=await win.webContents.executeJavaScript(`(async()=>{await window.api.create();const data=await window.api.load();if(data.meetings.length!==1)throw Error('Storage failure');await window.api.edit(data.meetings[0].id,{title:'Synthetic smoke fixture',lines:[{text:'Release check',speaker:'Test'}]});await window.api.trash(data.meetings[0].id,true);await window.api.trash(data.meetings[0].id,false);await window.api.start(data.meetings[0].id,false);await window.api.chunk(new Uint8Array([1,2,3]));await window.api.stop(2);const audio=await window.api.audio(data.meetings[0].id,0);if(audio.length!==3||audio[2]!==3)throw Error('Audio persistence failed');if(!document.querySelector('#record'))throw Error('UI missing');return 'PASS';})()`);await win.webContents.executeJavaScript('reload()');
 if(process.env.TOPMEETING_SMOKE_FIXTURE){
   await require('./packaged-checks.cjs').checkWorkspace(win,speech,root,process.env.TOPMEETING_SMOKE_MODELS);
 }else await require('./packaged-checks.cjs').checkResume(win);
 console.log('WINDOWS_SMOKE_'+result);await fs.writeFile(path.join(os.tmpdir(),'topmeeting-smoke-result.txt'),result);app.exit(0);}
}).catch(async error=>{
 try{
   if(smoke){
     const details=error?.stack || String(error);
     console.error(details);
     await fs.writeFile(path.join(os.tmpdir(),'topmeeting-smoke-result.txt'),'FAIL\n'+details);
   }else dialog.showErrorBox('TopMeeting 无法打开资料库',error.message+'\n'+app.getPath('userData'));
 }finally{app.exit(1);}
});
app.on('window-all-closed',()=>app.quit());

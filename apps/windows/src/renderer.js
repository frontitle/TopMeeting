const $=id=>document.getElementById(id);let state={meetings:[],config:{}},selected=null,recorder=null,stream=null,elapsed=0,started=0,timer=null,paused=false,busy=false,writes=Promise.resolve(),recordError=null;
const current=()=>state.meetings.find(m=>m.id===selected);
function notice(text){$('notice').textContent=text;}
function clock(seconds){
  const value=Math.max(0,Math.floor(Number(seconds)||0));
  const parts=[Math.floor(value/60)%60,value%60].map(n=>String(n).padStart(2,'0'));
  if(value>=3600)parts.unshift(String(Math.floor(value/3600)));
  return parts.join(':');
}
function displayedDuration(m){
  const live=recorder?.state==='recording' && !paused ? (Date.now()-started)/1000 : 0;
  return (m?.duration||0)+elapsed+live;
}
async function action(fn){try{await fn();}catch(e){notice(e.message);}}
async function reload(){state=await loadWorkspaceSnapshot();if(!state.meetings.some(m=>m.id===selected && !!m.deletedAt===$('trash').checked))selected=state.meetings.find(m=>!!m.deletedAt===$('trash').checked)?.id;render();}
function element(tag, className, text) {
  const node=document.createElement(tag);
  if(className)node.className=className;
  if(text!==undefined)node.textContent=text;
  return node;
}
const chosenPane=new Map();
function selectPane(pane,remember=true) {
  if(remember && selected)chosenPane.set(selected,pane);
  document.body.dataset.pane=pane;
  for(const button of document.querySelectorAll('.workspace-switch button'))button.setAttribute('aria-pressed',String(button.dataset.pane===pane));
}
function localDay(date){return Date.UTC(date.getFullYear(),date.getMonth(),date.getDate());}
const dayFormat=new Intl.DateTimeFormat('zh-CN',{year:'numeric',month:'long',day:'numeric'});
const shortDay=new Intl.DateTimeFormat('zh-CN',{month:'short',day:'numeric'});
const monthFormat=new Intl.DateTimeFormat('zh-CN',{year:'numeric',month:'long'});
const hourFormat=new Intl.DateTimeFormat('zh-CN',{hour:'2-digit',minute:'2-digit',hourCycle:'h23'});
function toneFor(id) {
  let hash=0;
  for(const c of (id||'未知'))hash=(hash*31+c.codePointAt(0))>>>0;
  return String(hash%4);
}
let editingVoice=null;
function editSpeaker(m,line,voice=null,save=null) {
  const name=element('button','speaker',voice?.name||line.speaker||'未标记');
  name.type='button';
  name.disabled=busy||!!m.deletedAt;
  name.setAttribute('aria-haspopup','dialog');
  name.setAttribute('aria-expanded','false');
  name.setAttribute('aria-label',(voice?'同段说话人':'说话人')+' · '+name.textContent+'，修改姓名');
  name.onclick=()=>{
    if(recorder)transcriptFollow.hold();
    editingVoice={anchor:name,m,line,voice,save};
    name.setAttribute('aria-expanded','true');
    $('speakerQuery').value='';
    renderSpeakerOptions();$('speakerPicker').showPopover();$('speakerQuery').focus();refreshDirectory();
  };
  return name;
}
function avatar(name,id) {
  const node=element('span','avatar');
  const anonymous=!name || /^(未标记|未知说话人|说话人\s*\d+|声音 [A-Z] ·)/.test(name);
  node.dataset.tone=toneFor(id||name);node.setAttribute('aria-hidden','true');
  if(anonymous){node.classList.add('anonymous');node.append(element('i','icon person'));}
  else node.textContent=Array.from(name.trim())[0]||'';
  return node;
}
let knownMeetings=null;
function refreshKnownNames(){
  if(knownMeetings===state.meetings)return;
  knownMeetings=state.meetings;
  const roster=$('knownSpeakers');roster.replaceChildren();
  const names=new Set(state.meetings.filter(item=>!item.deletedAt).flatMap(meeting=>[...meeting.lines.map(line=>line.speaker),...(meeting.speakers||[]).map(p=>p.name),...(meeting.overlapPassages||[]).flatMap(p=>[...(p.participants||[]).map(v=>v.name),...(p.tracks||[]).map(t=>t.label)])]).filter(name=>name && !['未标记','未知说话人'].includes(name) && !/^说话人 ?\d+$/.test(name)));
  for(const value of names){const option=document.createElement('option');option.value=value;roster.append(option);}
 }
document.addEventListener('focusin',e=>{if(e.target.matches('input[list="knownSpeakers"]'))refreshKnownNames();});
function renderSpeakerOptions() {
  if(!editingVoice)return;
  refreshKnownNames();
  const {m,line,voice}=editingVoice;
  const value=$('speakerQuery').value.trim(),filter=value.toLocaleLowerCase();
  const options=$('speakerOptions');options.replaceChildren();
  const currentNames=new Set([...(m.speakers||[]).map(p=>p.name),...m.lines.map(l=>l.speaker)]);
  const names=new Set([...currentNames,...Array.from($('knownSpeakers').options,o=>o.value)]);
  function add(label,display,source,isNew,personID) {
    const button=element('button','speaker-option');button.type='button';
    const photo=isNew?element('i','icon person-plus'):avatar(label,m.speakers?.find(p=>p.name===label)?.id);
    button.append(photo,element('span','option-name',display));
    if(source)button.append(element('small','option-origin',source));
    button.onclick=()=>action(()=>saveSpeaker(label,personID));options.append(button);
  }
  const represented=new Set();
  for(const person of directoryPeople){
    represented.add(person.name);
    if(!person.name.toLocaleLowerCase().includes(filter))continue;
    const here=person.meetingIDs.includes(m.id);
    const multiple=directoryPeople.some(other=>other.id!==person.id && other.name===person.name);
    add(person.name,person.name,multiple?personDescription(person):here?'本场':'已标记',false,person.id);
  }
  for(const n of names)if(!represented.has(n) && n && !['未标记','未知说话人'].includes(n) && !/^说话人\s*\d+$/.test(n) && n.toLocaleLowerCase().includes(filter)){
    add(n,n,currentNames.has(n)?'本场':'已标记',false);
  }
  if(value)add(value,'添加「'+value+'」为说话人','',true);
  if(!options.childElementCount)options.append(element('small','',value?'未匹配到说话人':'输入姓名，或从本场和历史姓名中选择'));
  const identity=voice?.id||line.speakerID;
  $('speakerHint').textContent=!line.recovery && identity && identity!=='unknown'?'应用到同一声纹的发言':'应用到这段发言';
  if(!recorder && !line.overlap && line.id && identity && identity!=='unknown' && m.recordings.length){
    const split=element('button','text-action','从这位说话人中拆分');
    split.onclick=()=>{ $('speakerPicker').hidePopover();action(()=>openSpeakerSplit(m,identity,line.id)); };
    $('speakerHint').append(document.createElement('br'),split);
  }
}
async function saveSpeaker(value,personID) {
  if(!editingVoice || !value)return;
  const {m,line,voice,save,anchor}=editingVoice;
  $('speakerPicker').hidePopover();
  const update={speaker:value};if(personID)update.personID=personID;
  if(voice)update.speakerID=voice.id;
  try{
    if(save)await save(value,personID);else await api.line(m.id,line.id,update);
  }finally{await reload();}
  if(transcriptFollow.holding(m.id)){
    const fresh=current(),visibleLines=new Map(transcriptTimeline(fresh).filter(entry=>entry.line).map(({line})=>[line.id,line]));
    for(const row of $('lines').querySelectorAll('.line')){
      const saved=visibleLines.get(row.dataset.lineId);
      if(!saved)continue;
      const rendered=renderLine(fresh,saved);
      row.querySelector('.line-head').replaceWith(rendered.querySelector('.line-head'));
      row.querySelector('.avatar').replaceWith(rendered.querySelector('.avatar'));
    }
    if(save && anchor.isConnected){anchor.textContent=value;anchor.setAttribute('aria-label','说话人 · '+value+'，修改姓名');}
  }
}
$('speakerPicker').addEventListener('beforetoggle',event=>{
  if(event.newState==='closed'){editingVoice?.anchor.setAttribute('aria-expanded','false');editingVoice=null;}
});
$('speakerQuery').oninput=renderSpeakerOptions;
$('speakerQuery').onkeydown=event=>{
  if(event.isComposing)return;
  if(event.key==='Enter'){
    event.preventDefault();action(()=>saveSpeaker($('speakerQuery').value.trim()));
  }
  else if(event.key==='ArrowDown'){event.preventDefault();$('speakerOptions').querySelector('button')?.focus();}
};
$('speakerOptions').onkeydown=event=>{
  const buttons=Array.from($('speakerOptions').querySelectorAll('button')),index=buttons.indexOf(document.activeElement);
  if(index<0)return;
  if(event.key==='ArrowDown'||event.key==='ArrowUp'){
    event.preventDefault();
    if(event.key==='ArrowUp'&&index===0)$('speakerQuery').focus();
    else buttons[Math.min(buttons.length-1,index+(event.key==='ArrowDown'?1:-1))].focus();
  }
};
function renderLine(m,line) {
  const row=element('article','line'), head=element('div','line-head');
  row.dataset.lineId=line.id;row.tabIndex=-1;
  row.dataset.tone=toneFor(line.speakerID||line.speaker);
  const recovery=line.recovery;
  const locked=busy||!!m.deletedAt||Boolean(recovery && (!recovery.passage.id || ['queued','running'].includes(state.reviews?.[m.id]?.phase)));
  const speaker=editSpeaker(m,line,null,recovery?(name,personID)=>api.editTrack(m.id,recovery.passage.id,recovery.index,{speaker:name,personID}):null);
  speaker.disabled=locked;
  head.append(speaker);
  for(const voice of line.voices||[]) {
    if(voice.id!==line.speakerID)head.append(editSpeaker(m,line,voice));
  }
  const index=m.recordings.indexOf(line.recording),offset=line.recordingOffset??(index===0?0:undefined);
  if(recovery?.track.audio){
    const play=element('button','passage-time',clock(line.start));
    play.title='回听这一路声音';play.setAttribute('aria-label',play.title+' '+line.speaker);
    play.disabled=!!recorder||busy;
    play.onclick=()=>action(()=>playAudio(recovery.track.audio,()=>api.trackAudio(m.id,recovery.passage.id,recovery.index),'audio/flac',0,null,'分轨 · '+line.speaker));
    row.append(play);
  } else if(index>=0 && Number.isFinite(offset) && Number.isFinite(line.start) && line.start>=offset) {
    const play=element('button','passage-time',clock(line.start));
    play.title='回听这段发言';play.setAttribute('aria-label',play.title+' '+clock(line.start));
    play.disabled=!!recorder||busy;
    play.onclick=()=>action(()=>playRecording(index,line.start-offset,line.end>line.start?line.end-offset:null));
    row.append(play);
  } else row.append(element('time','stamp',Number.isFinite(line.start)?clock(line.start):''));
  row.append(avatar(line.speaker,line.speakerID));
  if(recovery){
    const confirmed=recovery.track.textConfirmed;
    const status=element(confirmed?'span':'button','overlap-tag recovered-status',confirmed?'分轨 · 已核对':'分轨 · 待核对');
    if(!confirmed){status.title='确认这段分轨文字';status.disabled=locked;status.onclick=()=>action(async()=>{
      await api.editTrack(m.id,recovery.passage.id,recovery.index,{confirm:true,expectedText:line.text});await reload();
    });}
    head.append(status);
  }else if(line.overlap)head.append(element('span','overlap-tag','重叠发言'));
  const remove=element('button','line-remove','删除');
  remove.setAttribute('aria-label','删除这段发言');
  remove.disabled=locked;
  remove.onclick=()=>action(async()=>{
    if(recovery)await api.editTrack(m.id,recovery.passage.id,recovery.index,{exclude:true});
    else await api.line(m.id,line.id,{remove:true});
    row.remove();await reload();
  });
  head.append(remove);row.append(head);
  const text=element('div','line-text',line.text);
  text.setAttribute('role','textbox');text.setAttribute('aria-multiline','true');text.setAttribute('aria-label','实录文字');
  text.contentEditable=locked?'false':'plaintext-only';
  if(text.contentEditable==='false')text.setAttribute('aria-readonly','true');
  text.onblur=event=>{
    if(!event.relatedTarget?.closest('#correction'))action(()=>transcriptFollow.saveText(m,line,text));
  };
  row.append(text);
  return row;
}
const expandedPassages=new Map();
function editOverlapPair(m,passage) {
  const dialog=$('overlapPairDialog'), fields=[$('pairFirst'),$('pairSecond')];
  const pair=passage.participants || [];
  for(const [i,field] of fields.entries()){
    const person=pair[i], track=passage.tracks[i];
    const id=person?.id || track?.speakerID;
    field.value=m.speakers?.find(p=>p.id===id)?.name || person?.name || track?.label || '';
  }
  $('pairError').textContent='';
  $('pairRemove').hidden=pair.length===0;
  async function submit(names){
    $('pairConfirm').disabled=true;$('pairRemove').disabled=true;
    try{
      await api.labelOverlapPair(m.id,passage.id,names);
      dialog.close();await reload();
    }catch(error){$('pairError').textContent=error.message;}
    finally{$('pairConfirm').disabled=false;$('pairRemove').disabled=false;}
  }
  $('pairConfirm').onclick=()=>submit(fields.map(f=>f.value));
  $('pairRemove').onclick=()=>submit(null);
  $('pairClose').onclick=()=>dialog.close();
  dialog.showModal();
}
function renderSeparated(m,passage,originals) {
  const section=element('details','separated'), header=element('summary');
  const key=m.id+':'+(passage.id??passage.start);
  section.open=expandedPassages.get(key) ?? false;
  const pair=passage.participants?.map(person=>m.speakers?.find(p=>p.id===person.id)?.name || person.name);
  header.append(element('span','',pair?.length===2?pair.join(' + ')+' · 同时发言':passage.draft?'分轨草稿':'分轨候选 · 待听校'));
  section.addEventListener('toggle',()=>{if(section.isConnected)expandedPassages.set(key,section.open);});
  if(Number.isFinite(passage.start) && passage.start>=0){
    const precise=s=>clock(Math.floor(Math.round(s*100)/100))+'.'+String(Math.round(s*100)%100).padStart(2,'0');
    header.append(element('time','stamp',Number.isFinite(passage.end)?precise(passage.start)+'–'+precise(passage.end):clock(passage.start)));
  }
  const locked=busy||!!m.deletedAt||!passage.id||['queued','running'].includes(state.reviews?.[m.id]?.phase);
  if(passage.id){
    const mark=element('button','pair-button','标记两人同时发言');mark.disabled=locked;
    mark.onclick=()=>editOverlapPair(m,passage);section.append(mark);
    if(passage.tracks.length){
      const dismiss=element('button','quiet-action','移除此分轨');
      dismiss.disabled=locked;
      dismiss.onclick=()=>action(async()=>{if(passage.tracks.some(t=>t.audio===playback?.file))clearPlayback();await api.dismissPassage(m.id,passage.id);await reload();});
      section.append(dismiss);
    }
  }
  section.prepend(header);
  for(const source of originals){
    const original=element('p','source-quote');
    original.append(element('small','','原始实录'),document.createTextNode(source.text));section.append(original);
  }
  for(const [i,track] of passage.tracks.entries()) {
    if(!track)continue;
    const person=m.speakers?.find(p=>p.id===track.speakerID)?.name||track.label;
    const label=person||('声音 '+String.fromCharCode(65+i)+' · 身份待确认');
    const area=element('div','track'), bar=element('div','track-tools');
    const name=editSpeaker(m,{speaker:label},null,(speaker,personID)=>api.editTrack(m.id,passage.id,i,{speaker,personID}));
    name.disabled=locked;name.classList.add('track-name');
    bar.append(name);
    if(track.audio){
      const listen=element('button','track-listen','回听');
      listen.setAttribute('aria-label','回听 '+label+' 的分轨');listen.disabled=!!recorder || busy;
      listen.onclick=()=>action(()=>playAudio(track.audio,()=>api.trackAudio(m.id,passage.id,i),'audio/flac',0,null,'分轨 · '+label));
      bar.append(listen);
    }
    if(track.textConfirmed && !track.excluded)bar.append(element('span','track-status','文字已核对'));
    else if(track.text){
      const confirm=element('button','track-verify',track.excluded?'恢复到实录':'确认文字');
      confirm.disabled=locked;confirm.onclick=()=>action(async()=>{await api.editTrack(m.id,passage.id,i,{confirm:true});await reload();});
      bar.append(confirm);
    }
    const field=element('textarea');
    field.rows=1;field.value=(!track.textConfirmed && passage.draft?track.timelineText??track.text:track.text)||'';field.placeholder='未辨清，回听后补写';
    field.setAttribute('aria-label',label+' 的分轨文字');field.disabled=locked;
    field.onchange=()=>action(async()=>{await api.editTrack(m.id,passage.id,i,{text:field.value});await reload();});
    area.append(bar,field);section.append(area);
  }
  const remove=section.querySelector('.quiet-action');
  if(remove)section.append(remove);
  return section;
}
function transcriptLine(m,id){
  return transcriptTimeline(m).find(entry=>entry.line?.id===id)?.line;
}
function renderTranscript(m) {
  const fragment=document.createDocumentFragment();
  if(m)for(const entry of transcriptTimeline(m)){
    fragment.append(entry.kind==='review'?renderSeparated(m,entry.passage,entry.originals):renderLine(m,entry.line));
  }
  $('emptyLines').hidden=!m||fragment.childElementCount>0;
  $('lines').replaceChildren(fragment);
}
let visibleMeeting=null;
function render() {
  const m=current(), locked=!!recorder||busy;
  const scroll=document.querySelector('.transcript-scroll');
  const held=window.transcriptFollow?.holding(selected);
  const follow=!!recorder && !held && scroll.scrollHeight-scroll.clientHeight-scroll.scrollTop<16;
  if(playback && (playback.meeting!==selected || locked))clearPlayback();
  document.body.dataset.recording=String(!!recorder);
  $('trash').disabled=locked;
  const page=chosenPane.get(selected) || (held?'transcript':m?.notes?.trim()?'notes':'transcript');
  selectPane(page,false);
  renderNotes(m);
  updateRecordState();
  $('welcome').hidden=!!m;
  $('welcome').querySelector('h1').textContent=$('trash').checked?'最近删除':'开始第一场会议';
  $('welcome').querySelector('p').textContent=$('trash').checked?'这里显示已删除的会议。':'开始新录音后，可在这里查看实录、标记说话人。';
  document.querySelector('.workspace').hidden=!m;
  document.querySelector('main>header').hidden=!m;
  document.querySelector('.recordings').hidden=!m?.recordings.length && !playback;
  $('play').hidden=!m?.recordings.length;
  if(window.refreshGuidance)refreshGuidance(m);
  const speakerCount=m?meetingRoster(m).length:0;
  $('people').textContent=speakerCount+' 位说话人';
  $('people').disabled=!m;$('people').hidden=!speakerCount&&!recorder;
  renderLibrary();
  const date=m?new Date(m.date):null;
  const storedTitle=m?.title||'';
  const unnamed=['','新会议','未命名会议'].includes(storedTitle.trim());
  $('title').placeholder=m && unnamed?sidebarTitle(m):'输入会议名称';
  if(document.activeElement!==$('title'))$('title').value=unnamed?'':storedTitle;
  $('meetingDate').textContent=date && Number.isFinite(+date)?dayFormat.format(date):'';
  $('savedDuration').hidden=!m?.duration || !!recorder;
  $('savedDuration').textContent=clock(m?.duration);
  const manualSlot=!m && !$('trash').checked?$('welcomeActions'):$('manualTools');
  if($('manualMeeting').parentElement!==manualSlot)manualSlot.append($('manualMeeting'));
  $('manualMeeting').hidden=locked || $('trash').checked;
  $('meta').textContent=m?.lines.length?m.lines.length+' 段实录':'';
  $('time').textContent=clock(displayedDuration(m));
  $('recordings').replaceChildren();
  for(let i=0;i<(m?.recordings.length||0);i++){const o=document.createElement('option');o.value=i;o.textContent='录音 '+(i+1);$('recordings').append(o);}
  $('recordings').hidden=(m?.recordings.length||0)<2;
  if(playback?.url && m?.recordings.includes(playback.file))$('recordings').value=String(m.recordings.indexOf(playback.file));
  $('play').disabled=!m?.recordings.length||locked;
  if(!held || selected!==visibleMeeting)renderTranscript(m);
  window.transcriptFollow?.paint(m);
  if(selected!==visibleMeeting){scroll.scrollTop=0;$('meetingMenu').open=false;visibleMeeting=selected;}
  else if(follow)scroll.scrollTop=scroll.scrollHeight;
  for(const id of ['add','export'])$(id).disabled=!m||locked||!!m.deletedAt;
  $('export').hidden=!m?.lines.length && !m?.notes && !m?.overlapPassages?.length;
  const review=state.reviews?.[m?.id];
  const reviewing=review?.phase==='running'||review?.phase==='queued';
  $('moveToTrash').textContent=m?.deletedAt?'恢复会议':'删除会议';
  $('moveToTrash').classList.toggle('destructive',!m?.deletedAt);
  $('moveToTrash').disabled=!m||locked||reviewing;
  $('reviewOverlap').hidden=!m?.recordings.length||!!m.deletedAt;
  $('reviewOverlap').disabled=locked||reviewing;
  $('reviewStatus').textContent=review?.phase==='queued'?'分轨复核已排队':review?.phase==='running'
    ?'正在本机复核重叠发言 · 录音 '+review.index+' / '+review.total:review?.phase==='failed'?'分轨复核未完成，可在会议操作中重试。'+review.message:review?.phase==='cancelled'?'已暂停分轨复核，可在会议操作中继续。':'';
  $('reviewStatus').hidden=!$('reviewStatus').textContent;
  if(reviewing){
    const cancel=element('button','quiet-action','取消复核');cancel.onclick=()=>action(()=>api.cancelReview(m.id));
    $('reviewStatus').append(cancel);
  }
  $('erase').hidden=!m?.deletedAt;$('erase').disabled=locked||reviewing;
  $('resumeMeeting').disabled=busy;
  $('record').disabled=!recorder||busy;$('settings').disabled=locked;
  $('title').disabled=!m||busy||!!m.deletedAt;
  if(window.renderDocLinks)renderDocLinks(m);
  if(drawerPage==='people' && currentPerson())showPerson(currentPerson());
}
$('title').onchange=()=>action(async()=>{await api.edit(selected,{title:$('title').value});await reload();});
$('manualMeeting').onclick=()=>action(async()=>{
  if(busy||recorder)return;
  busy=true;render();
  try{
    const m=await api.create();
    selected=m.id;
    await api.addLine(m.id);
    showLibrary(false);
    await reload();
    selectPane('transcript');
  }finally{busy=false;render();}
  document.querySelector('.line-text')?.focus();
});
$('add').onclick=()=>action(async()=>{const m=current();await api.addLine(m.id);await reload();});
$('export').onclick=()=>action(()=>api.export(selected));
$('moveToTrash').onclick=()=>{const m=current();if(m)changeMeetingTrash(m);};
$('reviewOverlap').onclick=()=>action(async()=>{
  const id=selected,count=await api.reviewOverlap(id);
  await reload();if(selected===id)notice(count?'本地复核完成，找到 '+count+' 段可回听的分轨。':'本地复核完成，未找到可靠的双人片段。');
});
$('erase').onclick=()=>action(async()=>{if(await api.erase(selected)){selected=null;await reload();}});
$('settings').onclick=()=>{selectSettingsTab($('modelTab'));for(const [k,v]of Object.entries(state.config)){const input=$('config').elements.namedItem(k);if(input)input.value=v||'';}$('config').elements.token.value='';$('configError').textContent='';$('dialog').showModal();};$('close').onclick=()=>$('dialog').close();$('config').onsubmit=async e=>{e.preventDefault();try{await api.settings(Object.fromEntries(new FormData(e.target)));$('dialog').close();await reload();notice('配置已保存');}catch(error){$('configError').textContent=error.message;}};
window.addEventListener('beforeunload',e=>{if(recorder||busy){e.preventDefault();e.returnValue=false;}});
window.addEventListener('DOMContentLoaded',()=>action(reload),{once:true});

let playback = null;
function clearPlayback() {
  if (!playback) return;
  const audio = $('audio');
  audio.pause();
  audio.removeAttribute('src');
  audio.load();
  audio.hidden = true;
  $('playbackLabel').hidden=true;
  if (playback.url) URL.revokeObjectURL(playback.url);
  playback = null;
}
async function playRecording(index, from = 0, until = null) {
  const file = current()?.recordings[index];
  if (!file) return;
  $('recordings').value = String(index);
  return playAudio(file,()=>api.audio(selected,index),'audio/webm',from,until,'原音 · 录音 '+(index+1));
}
async function playAudio(file, read, mime, from = 0, until = null, label = '') {
  if (recorder || busy) return;
  const cached = playback?.file === file && playback.meeting === selected ? playback.url : null;
  const request = {meeting:selected, file, url:cached};
  if (!cached) clearPlayback();
  playback = request;
  try {
    if (!cached) {
      const bytes = await read();
      if (playback !== request) return;
      request.url = URL.createObjectURL(new Blob([bytes], {type:mime}));
    }
    const audio = $('audio');
    const fragment = '#t=' + from + (until === null ? '' : ',' + until);
    audio.src = request.url + fragment;
    audio.hidden = false;
    document.querySelector('.recordings').hidden=false;
    $('playbackLabel').textContent=label;$('playbackLabel').hidden=!label;
    await audio.play();
  } catch (error) {
    if (playback === request) { clearPlayback(); throw error; }
  }
}
$('play').onclick = () => action(() => playRecording(Number($('recordings').value)));

function meetingRoster(m){
  if(m.speakers?.length)return m.speakers;
  const byName=new Map();
  for(const line of m.lines){
    if(line.speaker && line.speaker!=='未标记' && !byName.has(line.speaker)){
      byName.set(line.speaker,{name:line.speaker,lineID:line.id});
    }
  }
  return [...byName.values()];
}
function renderPeople(){
  $('peopleList').replaceChildren();
  const m=current();if(!m)return;
  $('peopleHint').textContent=m.deletedAt?'恢复会议后可修改说话人姓名。':'修改姓名或选择已有人名，会同步到本场声纹和相关发言。';
  const roster=meetingRoster(m);
  for(const person of roster){
    const entry=element('div','voice-entry');entry.dataset.tone=toneFor(person.id);$('peopleList').append(entry);
    if(m.deletedAt){entry.append(element('span','voice-name',person.name));continue;}
    if(person.lineID){
      const link=element('button','quiet-action',person.name);
      link.title='前往发言并标注姓名';
      link.onclick=()=>action(async()=>{
        $('peopleDialog').close();
        await transcriptFollow.reveal(person.lineID);
        document.querySelector('.line[data-line-id="'+CSS.escape(person.lineID)+'"] .speaker')?.click();
      });
      entry.append(link);continue;
    }
    const field=document.createElement('input');field.value=person.name;field.setAttribute('list','knownSpeakers');field.setAttribute('aria-label','说话人姓名');
    field.onchange=async()=>{
      try{await api.nameSpeaker(m.id,person.id,field.value);await reload();renderPeople();}
      catch(error){$('personMessage').textContent=error.message;}
    };
    entry.append(field);
    if(!recorder && m.recordings.length){
      const split=element('button','quiet-action','拆分');
      split.onclick=()=>action(()=>openSpeakerSplit(m,person.id));entry.append(split);
    }
  }
  if(!roster.length)$('peopleList').textContent='等待可靠的单人发言。';
  $('undoSplit').hidden=!!m.deletedAt || !!recorder || !m.speakerSplits?.length;
}
$('people').onclick=()=>{$('personMessage').textContent='';renderPeople();$('peopleDialog').showModal();};
$('closePeople').onclick=()=>$('peopleDialog').close();

function selectSettingsTab(tab) {
  if(tab.id==='docsTab')showAccounts();
  for(const button of document.querySelectorAll('.settings-tabs [role=tab]')) {
    const active=button===tab;
    button.setAttribute('aria-selected',String(active));
    button.tabIndex=active?0:-1;
    $(button.getAttribute('aria-controls')).hidden=!active;
  }
}
const settingsTabs=Array.from(document.querySelectorAll('.settings-tabs [role=tab]'));
for(const [index,tab] of settingsTabs.entries()) {
  tab.onclick=()=>selectSettingsTab(tab);
  tab.onkeydown=event=>{
    let next;
    if(event.key==='ArrowDown')next=(index+1)%settingsTabs.length;
    else if(event.key==='ArrowUp')next=(index+settingsTabs.length-1)%settingsTabs.length;
    else if(event.key==='Home')next=0;
    else if(event.key==='End')next=settingsTabs.length-1;
    if(next!==undefined){event.preventDefault();selectSettingsTab(settingsTabs[next]);settingsTabs[next].focus();}
  };
}
for(const button of document.querySelectorAll('.workspace-switch button')) {
  button.onclick=()=>selectPane(button.dataset.pane);
}
document.addEventListener('pointerdown',event=>{
  if(!event.target.closest('#meetingMenu'))$('meetingMenu').open=false;
});
$('meetingMenu').addEventListener('keydown',event=>{
  if(event.key==='Escape'){$('meetingMenu').open=false;$('meetingMenu').querySelector('summary').focus();}
});
$('meetingMenu').addEventListener('click',event=>{
  if(event.target.closest('button'))$('meetingMenu').open=false;
});


function updateRecordState(){
  const status=$('recordState');
  const active=!!recorder;
  $('captureControls').hidden=!active;
  status.hidden=!recorder;status.textContent=paused?'已暂停':'录音中';
  status.dataset.paused=String(paused);
}

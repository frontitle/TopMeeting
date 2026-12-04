let archiveLimit=60;
const meetingText=new WeakMap();
function searchText(m){
  if(meetingText.has(m))return meetingText.get(m);
  const text=[m.title,m.project,m.notes,m.context,...(m.speakers||[]).map(p=>p.name),
    ...m.lines.flatMap(l=>[l.text,l.speaker,...(l.voices||[]).map(v=>v.name)]),
    ...(m.overlapPassages||[]).flatMap(p=>[...(p.participants||[]).map(v=>v.name),...(p.tracks||[]).flatMap(t=>[t.text,t.label])])
  ].join(' ').toLocaleLowerCase();
  meetingText.set(m,text);return text;
}
let projectKey=null;
function refreshProjects(){
  const projects=[...new Set(state.meetings.filter(m=>!!m.deletedAt===$('trash').checked).map(m=>m.project).filter(Boolean))].sort((a,b)=>a.localeCompare(b,'zh-CN'));
  const key=JSON.stringify(projects);
  if(key!==projectKey){
    const filter=$('projectFilter'),value=filter.value;
    filter.replaceChildren(new Option('所有项目','all'),new Option('未分类','none'),...projects.map(p=>new Option(p,'project:'+p)));
    filter.value=Array.from(filter.options).some(o=>o.value===value)?value:'all';
    $('knownProjects').replaceChildren(...projects.map(p=>new Option(p,p)));projectKey=key;
  }
}
function renderLibrary(force=false) {
  if(!force && drawerPage!=='archive')return;
  refreshProjects();
  const project=$('projectFilter').value;
  const recent=$('archiveTools').hidden;
  let matches=0;
  const nav=$('meetings'), fragment=document.createDocumentFragment();
  const query=$('search').value.toLowerCase().trim().split(/\s+/).filter(Boolean);
  const today=localDay(new Date());
  const groups=new Map();
  const trash=$('trash').checked;
  const meetings=state.meetings.filter(m=>!!m.deletedAt===trash)
    .sort((a,b)=>new Date(b.date)-new Date(a.date));
  for(const item of meetings) {
    if(query.length && !query.every(word=>searchText(item).includes(word)))continue;
    if(project==='none'&&item.project || project.startsWith('project:')&&item.project!==project.slice(8))continue;
    const date=new Date(item.date), valid=Number.isFinite(+date);
    const age=valid?(today-localDay(date))/86400000:Infinity;
    const days=$('meetingPeriod').value;
    if(days!=='all' && (age<0 || age>=Number(days)))continue;
    matches++;
    if(recent && matches>30)break;
    if(matches>archiveLimit)continue;
    const group=age===0?'今天':age===1?'昨天':age>1 && age<7?'近 7 天':valid?monthFormat.format(date):'更早';
    if(!groups.has(group)) {
      const section=element('div');
      section.append(element('h3','library-group',group));
      groups.set(group,section);fragment.append(section);
    }
    const row=element('button','meeting-row');
    row.disabled=!!recorder||busy;
    if(item.id===selected){row.classList.add('selected');row.setAttribute('aria-current','page');}
    row.title=sidebarTitle(item);
    row.append(element('span','meeting-name',sidebarTitle(item)));
    const stamp=valid?shortDay.format(date)+' '+hourFormat.format(date):'';
    const live=recorder && item.id===selected;
    const detail=[live?(paused?'已暂停':'录音中'):item.project,stamp].filter(Boolean).join(' · ');
    if(live)row.dataset.live=paused?'paused':'recording';
    if(detail)row.append(element('small','',detail));
    row.onclick=()=>{selected=item.id;render();};
    const shell=element('div','archive-row');shell.dataset.meetingId=item.id;
    const manage=element('button','archive-manage','•••');
    manage.title='管理「'+item.title+'」';manage.setAttribute('aria-label',manage.title);manage.disabled=row.disabled;
    manage.setAttribute('aria-haspopup','true');manage.onclick=()=>openArchiveMenu(item,manage);
    shell.append(row,manage);groups.get(group).append(shell);
  }
  if(!groups.size)fragment.append(element('p','library-empty',query.length?'没有匹配的会议':trash?'最近删除为空':$('meetingPeriod').value!=='all'?'这个时间段没有会议':'还没有会议记录'));
  if(!recent && matches>archiveLimit){
    const more=element('button','load-more','显示更多会议（'+(matches-archiveLimit)+'）');
    more.onclick=()=>{archiveLimit+=60;renderLibrary();};fragment.append(more);
  }
  nav.replaceChildren(fragment);
}

let drawerPage='archive', directoryPeople=[], directoryGeneration=0, selectedPerson=null;
let archiveId=null, formPersonId=null, mergingId=null;
const currentPerson=()=>directoryPeople.find(p=>p.id===selectedPerson);
let indexedMeetings,meetingById=new Map();
function relatedMeetings(p){
  if(indexedMeetings!==state.meetings){
    indexedMeetings=state.meetings;meetingById=new Map(indexedMeetings.filter(m=>!m.deletedAt).map(m=>[m.id,m]));
  }
  return (p?.meetingIDs||[]).map(id=>meetingById.get(id)).filter(Boolean);
}

function personDescription(person) {
  const meetings=relatedMeetings(person),last=meetings[0];
  const description=last?last.title:'尚无相关会议';
  const ambiguous=directoryPeople.some(p=>p.id!==person.id && p.name===person.name && relatedMeetings(p)[0]?.title===last?.title);
  return ambiguous?description+' · '+person.id.slice(-6):description;
}
async function refreshDirectory() {
  if(!api.participants)return;
  const revision=++directoryGeneration;
  try{
    const people=await api.participants();
    if(revision!==directoryGeneration||!Array.isArray(people))return;
    directoryPeople=people;
    $('directoryMessage').hidden=true;
    if(selectedPerson && !currentPerson())selectedPerson=null;
    renderDirectory();
    if(editingVoice && $('speakerPicker').matches(':popover-open'))renderSpeakerOptions();
  }catch(error){
    if(revision!==directoryGeneration)return;
    $('directoryMessage').hidden=false;
    $('directoryMessage').textContent=error.message;
  }
}
function showLibrary(show,focusSearch=false,page=drawerPage){
  drawerPage=show?page:'archive';
  const people=drawerPage==='people',tools=show && !people;
  $('archivePane').hidden=people;
  $('participantsPane').hidden=!people;
  $('archiveTools').hidden=!tools;
  $('drawerClose').hidden=!show;
  $('libraryToggle').hidden=show;
  $('libraryToggle').setAttribute('aria-expanded',String(tools));
  $('participantsToggle').setAttribute('aria-expanded',String(people));
  $('libraryTitle').textContent=people?'常用参会人':tools?'历史会议':'最近会议';
  if(!show){
    $('search').value='';
    $('meetingPeriod').value='all';$('projectFilter').value='all';
    archiveLimit=60;
    if($('trash').checked){$('trash').checked=false;action(reload);}
  }
  if(people){selectedPerson=null;renderDirectory();refreshDirectory();}
  else renderLibrary();
  const search=people?$('participantSearch'):$('search');
  if(focusSearch){search.focus();search.select();}
}
$('libraryToggle').onclick=()=>showLibrary(true,true,'archive');
$('participantsToggle').onclick=()=>showLibrary(drawerPage!=='people',false,'people');
$('drawerClose').onclick=()=>{const origin=drawerPage==='people'?$('participantsToggle'):$('libraryToggle');showLibrary(false);origin.focus();};
$('search').oninput=$('meetingPeriod').onchange=$('projectFilter').onchange=()=>{archiveLimit=60;renderLibrary(true);};
$('trash').onchange=()=>action(reload);
document.addEventListener('keydown',e=>{
  if(document.querySelector('dialog[open]')||document.querySelector(':popover-open'))return;
  if(e.key==='Escape'&&!$('drawerClose').hidden){$('drawerClose').click();}
  if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='n'&&!e.isComposing){e.preventDefault();if(!$('create').disabled&&!$('create').hidden)$('create').click();}
  if((e.ctrlKey||e.metaKey)&&e.key.toLowerCase()==='f'){
    e.preventDefault();showLibrary(true,true,'archive');
  }
});
let menuAnchor;
function openArchiveMenu(m,anchor){
  archiveId=m.id;menuAnchor=anchor;anchor.setAttribute('aria-expanded','true');
  $('renameMeeting').hidden=$('setProject').hidden=!!m.deletedAt;
  $('archiveTrash').textContent=m.deletedAt?'恢复会议':'移入最近删除';
  $('archiveTrash').classList.toggle('destructive',!m.deletedAt);
  $('archiveMenu').showPopover();
  (m.deletedAt?$('archiveTrash'):$('renameMeeting')).focus();
}
$('archiveMenu').addEventListener('beforetoggle',event=>{
  if(event.newState==='closed')menuAnchor?.removeAttribute('aria-expanded');
});
function openArchiveManager(field){
  $('archiveMenu').hidePopover();
  const m=state.meetings.find(m=>m.id===archiveId);if(!m || m.deletedAt)return;
  $('archiveName').value=m.title;$('archiveProject').value=m.project||'';refreshProjects();
  $('archiveError').textContent='';$('archiveDialog').showModal();$(field).focus();$(field).select();
}
$('renameMeeting').onclick=()=>openArchiveManager('archiveName');
$('setProject').onclick=()=>openArchiveManager('archiveProject');
async function formAction(dialog,feedback,operation){
  if(dialog.dataset.saving)return;
  dialog.dataset.saving='true';feedback.textContent='';
  const controls=[...dialog.querySelectorAll('input,select,button')], previous=controls.map(el=>el.disabled);
  controls.forEach(el=>{el.disabled=true;});
  try{await operation();dialog.close();}
  catch(error){feedback.textContent=error.message;}
  finally{delete dialog.dataset.saving;controls.forEach((el,i)=>{el.disabled=previous[i];});}
}
$('archiveDialog').addEventListener('close',()=>{
  if(!$('library').hidden)$('meetings').querySelector('[data-meeting-id="'+CSS.escape(archiveId)+'"] .archive-manage')?.focus({preventScroll:true});
});
for(const id of ['participantDialog','mergeDialog'])$(id).addEventListener('close',()=>{
  if(!$('library').hidden && !$('participantsPane').hidden)($('directoryBack')||$('newParticipant')).focus({preventScroll:true});
});
for(const button of document.querySelectorAll('[data-close]'))button.onclick=()=>$(button.dataset.close).close();
for(const id of ['archiveDialog','participantDialog','mergeDialog']){
  $(id).addEventListener('cancel',event=>{if($(id).dataset.saving)event.preventDefault();});
}
$('archiveForm').onsubmit=e=>{
  e.preventDefault();const title=$('archiveName').value.trim(),id=archiveId;
  if(!title)return;
  formAction($('archiveDialog'),$('archiveError'),async()=>{await api.edit(id,{title,project:$('archiveProject').value.trim()});await reload();});
};
function changeMeetingTrash(m){
  return action(async()=>{await api.trash(m.id,!m.deletedAt);await reload();});
}
$('archiveTrash').onclick=()=>{
  const m=state.meetings.find(m=>m.id===archiveId);if(!m)return;
  $('archiveMenu').hidePopover();changeMeetingTrash(m);
};
function renderDirectory(){
  const person=currentPerson(),list=$('directoryList'),detail=$('personDetail');
  $('directoryFilters').hidden=!!person;list.hidden=!!person;detail.hidden=!person;
  if(person){showPerson(person);return;}
  const query=$('participantSearch').value.trim().toLocaleLowerCase().split(/\s+/).filter(Boolean);
  const filtered=directoryPeople.filter(p=>{
    const text=[p.name,...relatedMeetings(p).map(m=>m.title)].join(' ').toLocaleLowerCase();
    return (!$('onlyFavorites').checked||p.favorite) && query.every(word=>text.includes(word));
  });
  const fragment=document.createDocumentFragment();
  for(const p of filtered){
    const button=element('button','directory-row');button.type='button';button.dataset.personId=p.id;
    const text=element('span','directory-row-text');text.append(element('strong','',p.name),element('small','',personDescription(p)));
    button.append(avatar(p.name,p.id),text);
    if(p.favorite){const star=element('span','favorite-mark','★');star.setAttribute('aria-label','已收藏');button.append(star);}
    button.onclick=()=>{selectedPerson=p.id;renderDirectory();$('directoryBack').focus();};fragment.append(button);
  }
  if(!filtered.length)fragment.append(element('p','library-empty',query.length?'没有匹配的参会人':$('onlyFavorites').checked?'还没有收藏的参会人':'在实录中标记姓名，或在这里新建参会人。'));
  list.replaceChildren(fragment);
}
function showPerson(p){
  const detail=$('personDetail'),group=element('div','directory-person'),text=element('div','directory-row-text');
  const back=element('button','directory-back','‹ 全部参会人');back.id='directoryBack';
  back.onclick=()=>{selectedPerson=null;renderDirectory();$('participantSearch').focus();};
  const meetings=relatedMeetings(p);
  text.append(element('strong','',p.name),element('small','',meetings.length+' 场相关会议'));
  const star=element('button','favorite-action',p.favorite?'★':'☆');
  star.type='button';star.setAttribute('aria-pressed',String(p.favorite));star.title=p.favorite?'取消收藏':'收藏参会人';star.setAttribute('aria-label',star.title);
  star.onclick=()=>directoryAction(async()=>{star.disabled=true;try{await api.favoriteParticipant(p.id,!p.favorite);await refreshDirectory();}finally{star.disabled=false;}});
  group.append(avatar(p.name,p.id),text,star);
  const actions=element('div','directory-actions');
  const rename=element('button','','修改姓名'),merge=element('button','','合并身份');
  rename.disabled=!!recorder||busy;merge.disabled=rename.disabled||directoryPeople.length<2;
  if(rename.disabled)rename.title=merge.title='会议结束后可管理跨会身份';
  rename.onclick=()=>openParticipantForm(p);merge.onclick=()=>openMerge(p);
  actions.append(rename,merge);
  const heading=element('h3','library-group','相关会议');
  detail.replaceChildren(back,group,actions,heading);
  for(const m of meetings){
    const row=element('button','meeting-row');row.append(element('span','meeting-name',m.title));
    const date=new Date(m.date);
    if(Number.isFinite(+date))row.append(element('small','',dayFormat.format(date)));
    row.disabled=!!recorder||busy;row.onclick=()=>{selected=m.id;$('trash').checked=false;showLibrary(false);render();};detail.append(row);
  }
  if(!meetings.length)detail.append(element('p','library-empty','还没有关联会议。'));
}
async function directoryAction(operation){
  try{await operation();}
  catch(error){$('directoryMessage').hidden=false;$('directoryMessage').textContent=error.message;}
}
$('participantSearch').oninput=$('onlyFavorites').onchange=renderDirectory;
function openParticipantForm(p){
  formPersonId=p?.id||null;
  $('participantFormTitle').textContent=p?'修改参会人姓名':'新建参会人';
  $('saveParticipant').textContent=p?'保存姓名':'创建';
  $('participantName').value=p?.name||'';$('participantError').textContent='';$('duplicateName').hidden=true;
  $('participantDialog').showModal();$('participantName').focus();$('participantName').select();
}
$('newParticipant').onclick=()=>openParticipantForm(null);
$('participantName').oninput=()=>{
  $('duplicateName').hidden=!directoryPeople.some(p=>p.id!==formPersonId && p.name===$('participantName').value.trim());
};
$('participantForm').onsubmit=e=>{
  e.preventDefault();const name=$('participantName').value.trim(),id=formPersonId;if(!name)return;
  formAction($('participantDialog'),$('participantError'),async()=>{
    const before=new Set(directoryPeople.map(p=>p.id));
    const result=id?await api.renameParticipant(id,name):await api.createParticipant(name);
    await reload();await refreshDirectory();
    selectedPerson=id||(typeof result==='string'?result:result?.id)||directoryPeople.find(p=>!before.has(p.id)&&p.name===name)?.id||null;
    renderDirectory();
  });
};
function openMerge(p){
  mergingId=p.id;const select=$('mergeTarget');
  const placeholder=element('option','','选择要保留的身份');placeholder.value='';select.replaceChildren(placeholder);
  for(const other of directoryPeople.filter(row=>row.id!==p.id)){
    const option=element('option','',other.name+' · '+personDescription(other));option.value=other.id;select.append(option);
  }
  $('mergeError').textContent='';$('confirmMerge').disabled=true;$('mergeImpact').textContent='';
  $('mergeDialog').showModal();select.focus();
}
$('mergeTarget').onchange=()=>{
  const source=directoryPeople.find(p=>p.id===mergingId),target=directoryPeople.find(p=>p.id===$('mergeTarget').value);
  $('confirmMerge').disabled=!source||!target;
  if(!source||!target){$('mergeImpact').textContent='';return;}
  const meetings=relatedMeetings(source);
  const example=meetings.slice(0,2).map(m=>'《'+m.title+'》').join('、');
  $('mergeImpact').textContent='将「'+source.name+'」（'+personDescription(source)+'）合并到「'+target.name+'」（'+personDescription(target)+'）。'+
    (meetings.length?'将更新 '+meetings.length+' 场会议中的身份关联'+(example?'，包括'+example:'')+'。':'将移除源身份并保留目标参会人。');
};
$('mergeForm').onsubmit=e=>{
  e.preventDefault();const source=mergingId,target=$('mergeTarget').value;
  if(!source||!target||source===target)return;
  formAction($('mergeDialog'),$('mergeError'),async()=>{
    await api.mergeParticipants(source,target);selectedPerson=target;await reload();await refreshDirectory();
  });
};

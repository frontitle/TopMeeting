let splitView=null;

function clearSplitPreview(){
  if(!splitView)return;
  splitView.preview=null;
  $('splitResults').replaceChildren();
  $('commitSplit').hidden=true;
  $('splitStatus').textContent='';
}

function selectedSpan(side){
  const key=$(side+'Anchor').value;
  if(!key || !splitView)return null;
  const [row,index]=JSON.parse(key);
  return {row:splitView.lines[row],index,span:splitView.lines[row].spans[index]};
}

function refreshSplitAnchors(){
  const {meeting,source,lines,initial}=splitView, target=$('splitTarget').value;
  clearSplitPreview();
  $('splitNameField').hidden=!!target;
  const name=meeting.speakers?.find(p=>p.id===source)?.name || lines.find(r=>r.person===source)?.name || '原说话人';
  $('firstCaption').textContent='保留为「'+name+'」的单人参照';
  $('secondCaption').textContent=target?'归入目标人员的单人参照':'拆出的另一位 · 单人参照';
  for(const side of ['first','second']){
    const select=$(side+'Anchor');
    select.replaceChildren(new Option('选择一段发言',''));
    lines.forEach((row,i)=>{
      if(side==='first'?row.person!==source:!((row.person===source && !row.locked) || row.person===target))return;
      row.spans.forEach((span,j)=>{
        if(side==='first' && span.end-span.start<1.5)return;
        const key=JSON.stringify([i,j]);
        const label=clock(row.offset+span.start)+'–'+clock(row.offset+span.end)+' · '+row.name+' · '+row.text.slice(0,30);
        select.add(new Option(label,key));
        if(side==='second' && row.id===initial && j===0)select.value=key;
      });
    });
  }
  enableSplitControls();
}

function enableSplitControls(){
  if(!splitView)return;
  const a=selectedSpan('first'), b=selectedSpan('second');
  const working=!!splitView.working;
  for(const control of ['firstAnchor','secondAnchor','splitTarget','splitName'])$(control).disabled=working;
  $('playFirst').disabled=working || !a;
  $('playSecond').disabled=working || !b;
  $('previewSplit').disabled=working || !a || !b || a.row.id===b.row.id || b.span.end-b.span.start<1.5;
  $('manualSplit').disabled=working || !b || b.row.locked || b.row.person!==splitView.source ||
    (!$('splitTarget').value && !$('splitName').value.trim());
  $('commitSplit').disabled=working || !splitView.checked.size || (!$('splitTarget').value && !$('splitName').value.trim());
}

async function openSpeakerSplit(meeting,source,initial=null){
  const lines=await api.splitLines(meeting.id);
  if(current()?.id!==meeting.id)return;
  splitView={meeting,source,initial,lines,checked:new Set()};
  $('splitName').value='';
  $('splitTarget').replaceChildren(new Option('新说话人',''));
  for(const p of meeting.speakers||[])if(p.id!==source)$('splitTarget').add(new Option(p.name,p.id));
  refreshSplitAnchors();
  if(!lines.some(r=>r.person===source && !r.locked))$('splitStatus').textContent='没有可重新归属的单人发言。';
  $('splitDialog').showModal();
}

function showSplitScores(view){
  const target=$('splitResults');target.replaceChildren();view.checked.clear();
  const counts={first:0,second:0,review:0};
  const entries=new Map(view.lines.map(row=>[row.id,row]));
  for(const item of view.preview.rows){
    const row=entries.get(item.id);
    counts[item.decision]++;
    const block=element('div','split-row');
    const label=element('label','check');
    const move=document.createElement('input');
    move.type='checkbox';move.checked=item.canMove && item.decision==='second';move.disabled=!item.canMove;
    if(move.checked)view.checked.add(row.id);
    move.onchange=()=>{if(move.checked)view.checked.add(row.id);else view.checked.delete(row.id);enableSplitControls();};
    const suggestion={first:'保留',second:'移给另一位',review:'待复核'}[item.decision];
    label.append(move,element('span','',clock(row.offset+row.spans[0].start)+' · '+suggestion+' · '+row.text));
    block.append(label);
    for(const window of item.windows){
      const {span,first,second}=window;
      const play=element('button','quiet-action',clock(row.offset+span.start)+' ▶');
      play.setAttribute('aria-label','回听比对片段 '+clock(row.offset+span.start));
      play.onclick=()=>action(()=>playRecording(span.index,span.start,span.end));
      const score=Number.isFinite(first)?'原说话人 '+first.toFixed(2)+' / 另一位 '+second.toFixed(2):'清晰单人语音不足';
      const detail=element('div','split-score');detail.append(play,element('small','',score));block.append(detail);
    }
    target.append(block);
  }
  $('splitStatus').textContent='保留 '+counts.first+' 段，建议移给另一位 '+counts.second+' 段，待复核 '+counts.review+' 段。下列分数为余弦相似度。';
  $('commitSplit').hidden=false;
}

for(const side of ['first','second']){
  $(side+'Anchor').onchange=()=>{clearSplitPreview();enableSplitControls();};
  $(side==='first'?'playFirst':'playSecond').onclick=()=>action(()=>{
    const {span}=selectedSpan(side);return playRecording(span.index,span.start,span.end);
  });
}
$('splitTarget').onchange=refreshSplitAnchors;
$('splitName').oninput=enableSplitControls;
$('manualSplit').onclick=async()=>{
  const view=splitView, choice=selectedSpan('second');
  if(!view || !choice || view.working)return;
  view.working=true;enableSplitControls();
  try{
    await api.manualSplit(view.meeting.id,view.source,choice.row.id,$('splitTarget').value,$('splitName').value);
    if(splitView===view)$('splitDialog').close();
    await reload();renderPeople();notice('已更改这一句的说话人。');
  }catch(error){if(splitView===view)$('splitStatus').textContent=error.message;}
  finally{if(splitView===view){view.working=false;enableSplitControls();}}
};
$('previewSplit').onclick=async()=>{
  const view=splitView;if(!view || view.working)return;
  clearSplitPreview();view.working=true;enableSplitControls();
  $('splitStatus').textContent='正在本机比对两位说话人的声音…';
  try{
    const choice=side=>{const {row,index}=selectedSpan(side);return {id:row.id,index};};
    const result=await api.previewSplit(view.meeting.id,{source:view.source,target:$('splitTarget').value,
      first:choice('first'),second:choice('second')});
    if(splitView===view){view.preview=result;showSplitScores(view);}
  }catch(error){if(splitView===view)$('splitStatus').textContent=error.message;}
  finally{if(splitView===view){view.working=false;enableSplitControls();}}
};
$('commitSplit').onclick=async()=>{
  const view=splitView;if(!view?.preview || view.working)return;
  view.working=true;enableSplitControls();
  try{
    await api.applySplit(view.meeting.id,view.preview.token,[...view.checked],$('splitName').value);
    if(splitView===view)$('splitDialog').close();
    await reload();renderPeople();notice('已拆分 '+view.checked.size+' 段发言。');
  }catch(error){if(splitView===view)$('splitStatus').textContent=error.message;}
  finally{if(splitView===view){view.working=false;enableSplitControls();}}
};
$('closeSplit').onclick=()=>$('splitDialog').close();
$('splitDialog').onclose=()=>{splitView=null;clearPlayback();};
$('undoSplit').onclick=async()=>{
  try{await api.undoSplit(current().id);await reload();renderPeople();$('personMessage').textContent='已撤销上次拆分。';}
  catch(error){$('personMessage').textContent=error.message;}
};

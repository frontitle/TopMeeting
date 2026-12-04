// Snapshots give a newly opened renderer the same provider state as live IPC.
// Each run is scoped to a meeting. An older snapshot must not undo an event
// delivered while the snapshot was crossing the process boundary.
const noteRuns=new Map(), noteRequests=new Map();
let noteRevision=0, noteFrame=0, streamTimer=0, lastPaint=0;
let presentedNote={};
const notePositions=new Map(),noteScroller=$('notes').parentElement;
noteScroller.addEventListener('scroll',()=>{
  if(presentedNote.id && noteScroller.clientHeight)notePositions.set(presentedNote.id,noteScroller.scrollTop);
},{passive:true});
async function loadWorkspaceSnapshot(){
  const revision=noteRevision, snapshot=await api.load();
  const summaries=snapshot.summaries||{};
  for(const id of new Set([...noteRuns.keys(),...Object.keys(summaries)])){
    if((noteRuns.get(id)?.revision||0)>revision)continue;
    if(summaries[id]){
      const incoming=summaries[id], last=noteRuns.get(id);
      const text=incoming.text ?? (incoming.phase==='failed' && last?.runID===incoming.runID?last?.text:undefined);
      noteRuns.set(id,{...incoming,text,revision});
    }
    else if(!noteRuns.get(id)?.localFailure)noteRuns.delete(id);
  }
  return snapshot;
}
function queueNotePaint(){
  if(noteFrame)return;
  const streaming=noteRuns.get(selected)?.phase==='receiving';
  const delay=streaming?150-(performance.now()-lastPaint):0;
  if(delay>0){
    if(!streamTimer)streamTimer=setTimeout(()=>{streamTimer=0;queueNotePaint();},delay);
    return;
  }
  clearTimeout(streamTimer);streamTimer=0;
  noteFrame=requestAnimationFrame(()=>{
    noteFrame=0;lastPaint=performance.now();renderNotes(current());
  });
}
const phaseLabels={
  unavailable:'未连接模型',configured:'连接未验证',preparing:'准备生成',requesting:'连接中',
  receiving:'生成中',saved:'纪要已保存',failed:'生成失败'
};
function renderNotes(m){
  const configured=Boolean(state.config?.base && state.config?.model);
  const run=noteRuns.get(m?.id);
  const phase=run?.phase || (noteRequests.has(m?.id)?'preparing':configured?'configured':'unavailable');
  const working=noteRequests.has(m?.id)||['preparing','requesting','receiving'].includes(phase);
  const active=Boolean(m && !m.deletedAt && !working && !busy);
  const input=m?.lines.some(l=>l.text?.trim()) || m?.overlapPassages?.some(p=>p.tracks?.some(t=>t.textConfirmed && t.text?.trim()));
  const control=$('summarize'), status=$('notesStatus');
  const actionable=active && (configured?input:!recorder);
  const command=!configured?'连接纪要服务':phase==='failed'?'重试生成纪要':m?.notes?'更新纪要':'生成纪要';
  const label=phaseLabels[phase]||phaseLabels.configured;
  control.dataset.phase=phase;
  control.setAttribute('aria-disabled',String(!actionable));
  control.title=actionable?label+' · '+command:label;
  control.setAttribute('aria-label',control.title);
  if(status.textContent!==label)status.textContent=label;
  status.classList.toggle('sr-only',phase==='saved');
  const error=$('notesError');
  error.hidden=phase!=='failed';
  const message=run?.message?.replace(/^Error invoking remote method '[^']+':\s*(?:Error:\s*)?/, '') || '请检查服务地址及模型配置。';
  const detail=!m?.notes && run?.text ? message+' · 已接收的部分尚未保存。' : message;
  if(!error.hidden && error.textContent!==detail)error.textContent=detail;

  const area=$('notes'), saved=m?.notes||'';
  const kind=saved?'saved':run?.text?'draft':'empty';
  const content=saved || (kind==='draft'?run.text:
    phase==='failed'?'纪要尚未生成。':working?'':!configured?'连接纪要服务后，可从实录生成纪要。':input?'已有实录，点击标题旁的图标生成纪要。':'等待本场第一段实录。');
  if(presentedNote.id!==m?.id || presentedNote.kind!==kind || presentedNote.content!==content){
    const scroller=area.parentElement, changedMeeting=presentedNote.id!==m?.id;
    area.dataset.content=kind;
    if(kind==='draft' && !changedMeeting && presentedNote.kind==='draft'){
      // Keep completed blocks attached while later tokens arrive so selecting
      // a sentence above the current paragraph stays possible during generation.
      const fragment=noteMarkdown.documentFor(content);
      let previous=area.firstChild;
      for(const block of [...fragment.childNodes]){
        const next=previous?.nextSibling;
        if(!previous)area.append(block);
        else if(!previous.isEqualNode(block))previous.replaceWith(block);
        previous=next;
      }
      while(previous){const next=previous.nextSibling;previous.remove();previous=next;}
    }else{
      area.replaceChildren(kind==='empty'?document.createTextNode(content):noteMarkdown.documentFor(content));
    }
    if(changedMeeting)scroller.scrollTop=notePositions.get(m?.id)||0;
    presentedNote={id:m?.id,kind,content};
  }
  if(kind==='saved' && m)noteMarkdown.updateSources(area,m);
}

api.onDelta(event=>{
  const {id,phase,runID}=event;
  if(!id||!runID||!['requesting','receiving','saved','failed'].includes(phase))return;
  const last=noteRuns.get(id);
  if(last?.runID && last.runID!==runID && phase!=='requesting')return;
  if(last?.runID===runID && ['failed','saved'].includes(last.phase))return;
  const next={runID,phase,revision:++noteRevision};
  if(phase==='receiving'){
    const previous=last?.text||'', chunk=String(event.delta||'');
    const end=Number.isInteger(event.length)?event.length:previous.length+chunk.length;
    const from=end-chunk.length;
    if(previous.length<from){
      // The beginning may have arrived before the renderer subscribed.
      action(async()=>{await loadWorkspaceSnapshot();queueNotePaint();});
      return;
    }
    next.text=previous+(end>previous.length?chunk.slice(previous.length-from):'');
  }
  if(phase==='failed')next.message=event.message;
  if(phase==='saved'||phase==='failed')next.text=last?.text;
  noteRuns.set(id,next);
  if(id===selected)queueNotePaint();
  if(phase==='saved' && !noteRequests.has(id))action(reload);
});

function requestNotes(id=selected){
  const pending=noteRequests.get(id);
  if(pending)return pending;
  const old=noteRuns.get(id);
  if(old?.localFailure)noteRuns.delete(id);
  const request=(async()=>{
    try{
      await Promise.resolve().then(()=>api.summarize(id));
      await reload();
    }catch(error){
      if(noteRequests.get(id)===request && noteRuns.get(id)?.phase!=='failed'){
        noteRuns.set(id,{phase:'failed',localFailure:true,message:error.message,revision:++noteRevision});
      }
      throw error;
    }finally{
      if(noteRequests.get(id)===request)noteRequests.delete(id);
      if(selected===id)renderNotes(current());
    }
  })();
  noteRequests.set(id,request);
  if(selected===id)renderNotes(current());
  return request;
}
$('summarize').onclick=()=>{
  if($('summarize').getAttribute('aria-disabled')==='true')return;
  if(!state.config?.base || !state.config?.model){
    $('settings').click();$('config').elements.base.focus();return;
  }
  requestNotes().catch(()=>{}); // The failure is announced next to the saved notes.
};

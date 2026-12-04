// Pause viewport updates independently from the microphone and the recording clock.
window.transcriptFollow=(()=>{
  let frozen=null, correction=null, refreshGeneration=0, pulling=false, dirty=false;
  const scroll=document.querySelector('.transcript-scroll');
  const editedText=new WeakMap(), pendingSaves=new Set();
  const holding=id=>Boolean(frozen && frozen.id===id);

  function paint(m){
    if(frozen && frozen.id!==m?.id){closeCorrection();frozen=null;}
    const held=holding(m?.id);
    const count=held?transcriptTimeline(m).filter(entry=>entry.line && !frozen.ids.has(entry.line.id)).length:0;
    $('follow').hidden=!recorder&&!held;
    $('follow').textContent=held?'跟随已暂停':'跟随最新';
    $('follow').title=held?'恢复跟随最新发言':'暂停跟随实录';
    $('follow').setAttribute('aria-pressed',String(!held));
    $('latest').hidden=!count;
    $('latest').textContent='↓ '+count+' 条新发言';
  }
  function hold(){
    const m=current();if(!m || holding(m.id))return;
    const shown=Array.from($('lines').querySelectorAll('.line'),row=>row.dataset.lineId);
    frozen={id:m.id,ids:new Set(shown)};paint(m);
  }
  function closeCorrection(){
    correction=null;
    if($('correction').matches(':popover-open'))$('correction').hidePopover();
    if(globalThis.CSS?.highlights)CSS.highlights.delete('selected-word');
  }
  async function resume(toBottom=true){
    const edit=correction;
    if(edit)await saveText(edit.m,edit.line,edit.field);
    await Promise.all(pendingSaves);
    closeCorrection();getSelection()?.removeAllRanges();
    $('follow').focus();frozen=null;await reload();
    if(toBottom)scroll.scrollTop=scroll.scrollHeight;
  }

  // Render notifications can arrive while the editor owns focus. Coalesce
  // snapshots and update only the pending count until the reader resumes.
  async function changed(id){
    if(id!==selected)return;
    dirty=true;
    if(pulling)return;
    pulling=true;
    try{
      while(dirty){
        dirty=false;const view=selected,version=refreshGeneration, data=await loadWorkspaceSnapshot();
        if(view!==selected)continue;
        if(version!==refreshGeneration){dirty=true;continue;}
        state=data;
        const focused=document.activeElement;
        if(recorder && focused?.closest('.line-text,.separated textarea,#speakerPicker,#correction'))hold();
        if(holding(selected)){
          paint(current());
          renderNotes(current());
        }else render();
      }
    }finally{pulling=false;}
  }
  async function saveText(m,line,field){
    const text=field.innerText.replace(/\r\n/g,'\n');
    if(text===line.text)return;
    if(editedText.get(field)?.text===text)return editedText.get(field).promise;
    const expected=line.text;
    const recovered=line.recovery;
    const change=recovered?api.editTrack(m.id,recovered.passage.id,recovered.index,{text,expectedText:expected})
      :api.line(m.id,line.id,{text,expectedText:expected});
    const promise=change.then(()=>{
      line.text=text;
      const meeting=state.meetings.find(item=>item.id===m.id);
      if(recovered){
        const saved=meeting?.overlapPassages?.find(p=>p.id===recovered.passage.id)?.tracks[recovered.index];
        if(saved){saved.text=text;saved.textConfirmed=true;}
      }else{
        const saved=meeting?.lines.find(item=>item.id===line.id);
        if(saved)saved.text=text;
      }
      ++refreshGeneration;
    }).finally(()=>{pendingSaves.delete(promise);if(editedText.get(field)?.promise===promise)editedText.delete(field);});
    pendingSaves.add(promise);editedText.set(field,{text,promise});return promise;
  }

  function positionWordBox(){
    if(!correction)return;
    const rect=correction.range.getBoundingClientRect(),bounds=scroll.getBoundingClientRect(),box=$('correction');
    if(rect.bottom<bounds.top || rect.top>bounds.bottom){closeCorrection();return;}
    const x=Math.max(8,Math.min(innerWidth-box.offsetWidth-8,(rect.left+rect.right-box.offsetWidth)/2));
    const y=rect.bottom+6+box.offsetHeight<innerHeight?rect.bottom+6:rect.top-box.offsetHeight-6;
    box.style.left=x+'px';box.style.top=Math.max(2,y)+'px';
  }
  function pickWord(){
    const selection=getSelection();
    if(document.activeElement?.closest('#correction'))return;
    if(!selection?.rangeCount || selection.isCollapsed){closeCorrection();return;}
    const range=selection.getRangeAt(0),field=range.startContainer.parentElement?.closest('.line-text');
    if(!field || !field.contains(range.endContainer) || !field.isContentEditable || !selection.toString().trim()){closeCorrection();return;}
    const m=current(),line=m && transcriptLine(m,field.closest('.line').dataset.lineId);
    if(!line || selection.toString().length>300)return;
    if(recorder)hold();
    const selected=range.cloneRange();
    correction={m,line,field,range:selected,original:selected.toString(),before:field.innerText};
    $('correctedWord').value=selected.toString();
    if(globalThis.CSS?.highlights)CSS.highlights.set('selected-word',new Highlight(selected));
    if(!$('correction').matches(':popover-open'))$('correction').showPopover();
    positionWordBox();
  }
  $('correction').onsubmit=e=>{
    e.preventDefault();const edit=correction;if(!edit)return;
    action(async()=>{
      const value=$('correctedWord').value.trim();
      if(!value)return;
      if(!edit.field.isConnected || edit.before!==edit.field.innerText || edit.original!==edit.range.toString())
        throw new Error('选中文字已变化，请重新选择。');
      // Replace exactly this occurrence; repeated words elsewhere are untouched.
      const snapshot=edit.field.cloneNode(true),range=edit.range.cloneRange();
      range.deleteContents();range.insertNode(document.createTextNode(value));
      try{await saveText(edit.m,edit.line,edit.field);}
      catch(error){edit.field.replaceChildren(...snapshot.childNodes);closeCorrection();throw error;}
      closeCorrection();getSelection()?.removeAllRanges();
      if(!recorder && holding(edit.m.id)){frozen=null;await reload();}
      else paint(current());
    });
  };
  document.addEventListener('selectionchange',pickWord);
  scroll.addEventListener('focusin',e=>{if(recorder && e.target.closest('.line-text,.track textarea'))hold();});
  document.addEventListener('keydown',e=>{
    if(e.key==='Escape' && correction){e.preventDefault();const field=correction.field;closeCorrection();getSelection()?.removeAllRanges();field.focus();}
    else if(correction && !e.isComposing && (e.key==='F2' || (e.altKey && e.key==='Enter'))){e.preventDefault();$('correctedWord').focus();$('correctedWord').select();}
  });
  document.addEventListener('pointerdown',e=>{
    if(correction && !e.target.closest('#correction,.line-text'))closeCorrection();
  });
  scroll.addEventListener('scroll',()=>{
    positionWordBox();
    if(recorder && scroll.clientHeight && scroll.scrollHeight-scroll.scrollTop-scroll.clientHeight>16)hold();
  },{passive:true});
  $('follow').onclick=()=>action(()=>holding(selected)?resume():hold());
  $('latest').onclick=()=>action(resume);
  async function reveal(lineId){
    const selector='.line[data-line-id="'+CSS.escape(lineId)+'"]';
    let row=document.querySelector(selector);
    if(!row && holding(selected)){
      await resume(false);
      row=document.querySelector(selector);
    }
    if(!row)return;
    selectPane('transcript');
    if(recorder)hold();
    row.focus({preventScroll:true});
    row.scrollIntoView({block:'center',behavior:matchMedia('(prefers-reduced-motion: reduce)').matches?'instant':'smooth'});
  }
  return {paint,holding,hold,changed,saveText,reveal};
})();

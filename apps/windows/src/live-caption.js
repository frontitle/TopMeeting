// Both listening surfaces fit the newest whole graphemes within one line.
function listeningCaption(container){
  const output=container.querySelector('span');
  const brush=document.createElement('canvas').getContext('2d');
  const graphemes=new Intl.Segmenter(undefined,{granularity:'grapheme'});
  let text='';
  function fit(){
    const width=container.clientWidth-2;
    if(width<=0)return;
    const style=getComputedStyle(container);
    brush.font=style.fontWeight+' '+style.fontSize+' '+style.fontFamily;
    brush.letterSpacing=style.letterSpacing;
    let visible=text;
    if(brush.measureText(text).width>width){
      const parts=Array.from(graphemes.segment(text));
      let from=parts.length;
      while(from>0 && brush.measureText(text.slice(parts[from-1].index)).width<=width)from--;
      visible=from<parts.length?text.slice(parts[from].index):'';
    }
    if(output.textContent!==visible)output.textContent=visible;
  }
  new ResizeObserver(fit).observe(container);
  return state=>{
    const next=String(state.text || (state.paused?'已暂停':state.recordingOnly?'仅录音':'正在聆听…'));
    if(text===next)return;
    text=next;container.setAttribute('aria-label','实时字幕，'+text);fit();
  };
}

function listeningSpeaker(state){
  const names=[...new Set([state.speaker,...(state.voices||[]).map(v=>v.name)].filter(
    name=>name && !['unknown','未标记','未知说话人'].includes(name)
  ))];
  if(!state.overlap)return names[0]||'';
  return names.length>1?names.join('、'):names.length?names[0]+' · 同时发言':'同时发言';
}

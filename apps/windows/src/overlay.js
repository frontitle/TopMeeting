const bars=document.querySelectorAll('#wave i');
const showCaption=listeningCaption(document.querySelector('#caption'));
const speaker=document.querySelector('#speaker');
let lastRevision=null,levelTimeout;
let decibels=Array(12).fill(-85);
function activity(rms){
  const level=Math.max(-85,20*Math.log10(Math.max(0,Number(rms)||0)));
  decibels.shift();decibels.push(level);
  const ordered=[...decibels].sort((a,b)=>a-b);
  const floor=ordered[Math.floor((ordered.length-1)/5)];
  const peak=Math.max(...decibels.slice(-2));
  const excess=peak-Math.max(-68,floor+4);
  return excess>0?Math.min(1,.24+excess/27):0;
}

function soundLevel(level){
  document.body.dataset.sound=String(level>.055);
  document.body.style.setProperty('--glow',String(Math.min(.76,.34+level*.45)));
  bars.forEach((bar,i)=>{
    const baseline=[4,8,12,7,4][i];
    bar.style.height=(baseline+level*[3,4,3,6,2][i])+'px';
  });
}

listening.onState(state=>{
  const paused=Boolean(state.paused);
  document.body.dataset.paused=String(paused);
  showCaption(state);
  const current=listeningSpeaker(state);
  speaker.textContent=paused?'已暂停':current || (state.recordingOnly?'仅录音':state.text?'说话人待确认':'正在聆听');
  speaker.title=speaker.textContent;
  const seconds=Math.max(0,Math.floor(Number(state.duration)||0));
  const time=[Math.floor(seconds/60)%60,seconds%60].map(v=>String(v).padStart(2,'0'));
  if(seconds>=3600)time.unshift(String(Math.floor(seconds/3600)));
  document.querySelector('time').textContent=time.join(':');
  const pause=document.querySelector('#pause');pause.title=paused?'继续录音':'暂停录音';pause.ariaLabel=pause.title;
  if(paused || state.levelRevision===undefined || state.levelRevision!==lastRevision){
    clearTimeout(levelTimeout);
    if(paused || state.levelRevision===0)decibels.fill(-85);
    soundLevel(paused?0:activity(state.level));
    if(!paused)levelTimeout=setTimeout(()=>soundLevel(0),800);
  }
  lastRevision=state.levelRevision;
});
let dragging=false,origin=null;
document.body.onpointerdown=event=>{
  if(event.button!==0 || event.target.closest('button'))return;
  origin={x:event.screenX,y:event.screenY};dragging=false;
  document.body.setPointerCapture(event.pointerId);listening.drag?.('begin');
};
document.body.onpointermove=event=>{
  if(!origin)return;
  dragging ||= Math.hypot(event.screenX-origin.x,event.screenY-origin.y)>=4;
  if(dragging)listening.drag?.('move');
};
document.body.onpointerup=document.body.onpointercancel=()=>{origin=null;listening.drag?.('finish');};
document.body.ondblclick=event=>{if(!dragging&&!event.target.closest('button'))listening.open();};
document.querySelector('#compactOpen').onclick=()=>listening.open();
document.querySelector('#pause').onclick=()=>listening.pause();
document.querySelector('#end').onclick=()=>listening.end();

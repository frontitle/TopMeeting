const {randomUUID} = require('node:crypto');

function splitLines(meeting) {
  const entries=[];
  for(const line of meeting.lines){
    if(!line.id || !line.speakerID || line.speakerID==='unknown' || line.overlap ||
        line.voices?.some(v=>v.id!==line.speakerID))continue;
    const file=line.recording || (meeting.recordings.length===1 ? meeting.recordings[0] : null);
    const index=meeting.recordings.indexOf(file);
    const offset=line.recordingOffset ?? meeting.recordingOffsets?.[file] ?? (index===0 ? 0 : undefined);
    if(index<0 || !Number.isFinite(offset) || !Number.isFinite(line.start) || !Number.isFinite(line.end) ||
        line.start<offset || line.end-line.start<.8)continue;
    if(meeting.overlapPassages?.some(p=>(!p.recording || p.recording===file) && p.start<line.end && line.start<p.end))continue;
    // A Windows paragraph can last 45 seconds. Compare all of its windows
    // before suggesting a single change to the attribution of the whole line.
    const length=line.end-line.start, count=Math.ceil(length/8);
    const spans=Array.from({length:count},(_,i)=>({
      index,start:line.start-offset+length*i/count,end:line.start-offset+length*(i+1)/count
    }));
    entries.push({id:line.id,person:line.speakerID,name:line.speaker,text:line.text,
      locked:!!line.speakerLocked || !!line.manualSplit,offset,spans});
  }
  return entries;
}

function planSplit(meeting, selection) {
  const entries=splitLines(meeting);
  const choices=[selection?.first,selection?.second].map(choice=>{
    const row=entries.find(entry=>entry.id===choice?.id);
    const span=row?.spans[choice?.index];
    if(!span || span.end-span.start<1.5)throw new Error('请选择两段较清晰的单人发言。');
    return {row,span};
  });
  const [a,b]=choices;
  if(a.row.id===b.row.id || a.row.person!==selection.source || ![selection.source,selection.target].includes(b.row.person) ||
      (b.row.person===selection.source && b.row.locked) ||
      (a.span.index===b.span.index && a.span.start<b.span.end && b.span.start<a.span.end))
    throw new Error('两个参照必须来自对应人员的不同单人片段。');
  if(selection.target && (selection.target===selection.source || !meeting.speakers?.some(p=>p.id===selection.target)))
    throw new Error('目标说话人已变化。');
  const rows=entries.filter(row=>row.person===selection.source && !row.locked);
  if(!rows.length)throw new Error('没有可以重新归属的单人发言。');
  const request={anchors:choices.map(c=>c.span),spans:rows.flatMap(row=>row.spans)};
  const stamp=JSON.stringify([selection,choices.map(c=>[c.row.person,c.span]),rows.map(r=>[r.id,r.spans]),meeting.recordings]);
  return {rows,request,stamp,firstID:a.row.id};
}

function splitResult(plan, scores) {
  if(!Array.isArray(scores) || scores.length!==plan.request.spans.length)
    throw new Error('声纹比对结果不完整，请重新分析。');
  let index=0;
  return plan.rows.map(row=>{
    const windows=row.spans.map(span=>{
      const s=scores[index++];
      if(!s || !['first','second','review'].includes(s.decision) ||
          ((s.decision!=='review' || s.first!=null || s.second!=null) &&
            ![s.first,s.second].every(x=>Number.isFinite(x) && x>=-1 && x<=1)))throw new Error('声纹比对分数无效。');
      return {span,first:s.first,second:s.second,decision:s.decision};
    });
    const decision=windows.every(w=>w.decision==='second')?'second':
      windows.every(w=>w.decision==='first')?'first':'review';
    const conflicting=windows.some(w=>w.decision==='first') && windows.some(w=>w.decision==='second');
    return {id:row.id,windows,decision,canMove:row.id!==plan.firstID && !conflicting && windows.every(w=>Number.isFinite(w.first))};
  });
}

const attributionFields=['speakerID','speaker','voices','namedIdentity','personID','splitAction','manualSplit'];
function originalAttribution(row) {
  return Object.fromEntries(attributionFields.filter(key=>Object.hasOwn(row,key)).map(key=>[key,row[key]]));
}

async function saveSplit(meeting, patch, persist) {
  const original=Object.fromEntries(Object.keys(patch).map(key=>[key,meeting[key]]));
  Object.assign(meeting,patch);
  try{await persist();}
  catch(error){
    for(const [key,value] of Object.entries(original)){
      if(value===undefined)delete meeting[key];else meeting[key]=value;
    }
    throw error;
  }
}

async function applySplit(meeting, preview, ids, name, persist) {
  if(!preview || preview.stamp!==planSplit(meeting,preview.selection).stamp)
    throw new Error('实录已变化，请重新比对。');
  if(!Array.isArray(ids) || !ids.length || ids.some(id=>!preview.rows.some(row=>row.id===id && row.canMove)))
    throw new Error('请选择有单人声纹结果的片段。');
  await moveLines(meeting,preview.selection.target,ids,name,persist);
}

async function manualSplit(meeting,source,lineID,targetID,name,persist) {
  const row=splitLines(meeting).find(r=>r.id===lineID && r.person===source && !r.locked);
  if(!row || targetID===source || (targetID && !meeting.speakers?.some(p=>p.id===targetID)))
    throw new Error('这段发言或目标人员已变化，请重新选择。');
  await moveLines(meeting,targetID,[lineID],name,persist,true);
}

async function moveLines(meeting,targetID,ids,name,persist,manual=false) {
  const selected=new Set(ids);
  const speakers=meeting.speakers || [];
  let target=speakers.find(person=>person.id===targetID);
  if(!target){
    const label=String(name || '').trim();
    if(!label || label.length>60 || speakers.some(p=>p.name===label))throw new Error('请为新说话人填写一个不同的姓名。');
    target={id:'split:'+randomUUID(),name:label,localSplit:true};
  }
  const action={id:randomUUID(),target:target.id,created:!targetID,before:Object.create(null)};
  const lines=meeting.lines.map(row=>{
    if(!selected.has(row.id))return row;
    action.before[row.id]=originalAttribution(row);
    const result={...row,speakerID:target.id,speaker:target.name,voices:[{id:target.id,name:target.name}],
      namedIdentity:!!target.named,splitAction:action.id};
    if(target.personID)result.personID=target.personID;else delete result.personID;
    if(manual)result.manualSplit=true;
    return result;
  });
  await saveSplit(meeting,{lines,speakers:action.created?[...speakers,target]:speakers,
    speakerSplits:[...(meeting.speakerSplits||[]),action]},persist);
}

async function undoSplit(meeting, persist) {
  const actions=meeting.speakerSplits || [], action=actions.at(-1);
  if(!action)throw new Error('没有可撤销的拆分。');
  const lines=meeting.lines.map(row=>{
    if(row.splitAction!==action.id || row.speakerLocked || !Object.hasOwn(action.before,row.id))return row;
    const restored={...row};
    for(const key of attributionFields)delete restored[key];
    Object.assign(restored,action.before[row.id]);
    const person=meeting.speakers?.find(p=>p.id===restored.speakerID);
    if(person){
      restored.speaker=person.name;
      if(restored.voices)restored.voices=restored.voices.map(v=>v.id===person.id ? {...v,name:person.name} : v);
    }
    return restored;
  });
  const inUse=lines.some(row=>row.speakerID===action.target || row.voices?.some(v=>v.id===action.target)) ||
    meeting.overlapPassages?.some(p=>p.tracks?.some(t=>t.speakerID===action.target));
  const speakers=action.created && !inUse?meeting.speakers.filter(p=>p.id!==action.target):meeting.speakers;
  await saveSplit(meeting,{lines,speakers,speakerSplits:actions.slice(0,-1)},persist);
}

module.exports={splitLines,planSplit,splitResult,applySplit,manualSplit,undoSplit};

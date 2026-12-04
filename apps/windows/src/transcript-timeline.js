// Rebuild the visible queue from its archived sources. Review retries, renaming
// and corrections all address the same track, without copying editable text.
function transcriptTimeline(meeting,{confirmedOnly=false}={}){
  const lines=meeting.lines||[],passages=[],known=new Set(),hidden=new Set();
  const words=text=>(text||'').normalize('NFKC').toLocaleLowerCase().replace(/[^\p{L}\p{N}]/gu,'');
  const originalsByText=new Map();
  if(meeting.overlapPassages?.length){
    for(const line of lines){
      if(line.speakerLocked || line.textEdited || !Number.isFinite(line.start) || !Number.isFinite(line.end))continue;
      const key=words(line.text);
      if(!key)continue;
      if(!originalsByText.has(key))originalsByText.set(key,[]);
      originalsByText.get(key).push(line);
    }
  }
  const sameRecording=(line,passage)=>line.recording && passage.recording
    ? line.recording===passage.recording : (meeting.recordings?.length||0)<=1;
  for(const passage of meeting.overlapPassages||[]){
    if(!Array.isArray(passage?.tracks))continue;
    const key=passage.id ?? JSON.stringify([passage.recording,passage.start,passage.end]);
    if(known.has(key))continue;
    known.add(key);
    const rows=[];
    for(const [index,track] of passage.tracks.entries()){
      if(!track || track.excluded || (!track.textConfirmed && (confirmedOnly || passage.draft!==true)))continue;
      const text=(track.textConfirmed?track.text:track.timelineText??track.text)?.trim();
      if(!text)continue;
      const speaker=(meeting.speakers||[]).find(p=>p.id===track.speakerID)?.name || track.label || ('声音 '+String.fromCharCode(65+index)+' · 身份待确认');
      const timed=Number.isFinite(track.start) && Number.isFinite(track.end) && track.start>=passage.start &&
        track.end>track.start && track.end<=passage.end;
      const line={id:'overlap:'+key+':'+index,recording:passage.recording,
        start:timed?track.start:passage.start,end:timed?track.end:passage.end,
        text,speaker,speakerID:track.speakerID,overlap:true,recovery:{passage,index,track}};
      rows.push({kind:'track',line});
    }
    if(!rows.length && passage.participants?.length!==2 &&
        (confirmedOnly || !passage.tracks.some(t=>t?.text?.trim() || t?.audio)))continue;
    const originals=[];
    if(Number.isFinite(passage.start) && Number.isFinite(passage.end) && rows.length){
      for(const row of rows)for(const line of originalsByText.get(words(row.line.text))||[]){
        if(hidden.has(line) || !sameRecording(line,passage) || line.end<=passage.start || line.start>=passage.end ||
          line.start<passage.start-.25 || line.end>passage.end+.25)continue;
        hidden.add(line);originals.push(line);
      }
    }
    const at=Number.isFinite(passage.start)?passage.start:Infinity;
    let last=at;
    for(const entry of rows){
      const start=Number.isFinite(entry.line.start)?entry.line.start:at;
      passages.push({at:start,entry});last=Math.max(last,start);
    }
    passages.push({at:last,entry:{kind:'review',passage,originals}});
  }
  passages.sort((a,b)=>a.at-b.at);
  const result=[];let next=0;
  for(const [i,line] of lines.entries()){
    if(Number.isFinite(line.start)){
      while(next<passages.length && passages[next].at<line.start)result.push(passages[next++].entry);
    }
    if(!hidden.has(line))result.push({kind:'line',line});
    // A manually added, untimed paragraph retains its original place; passages
    // inside the preceding timed paragraph still precede the manual entry.
    if(Number.isFinite(line.end) && !Number.isFinite(lines[i+1]?.start)){
      while(next<passages.length && passages[next].at<line.end)result.push(passages[next++].entry);
    }
  }
  while(next<passages.length)result.push(passages[next++].entry);
  return result;
}
if(typeof module!=='undefined')module.exports={transcriptTimeline};

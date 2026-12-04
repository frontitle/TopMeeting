const test=require('node:test'), assert=require('node:assert/strict');
const {planSplit,splitLines,splitResult,applySplit,manualSplit,undoSplit}=require('../src/speaker-split.cjs');

function meeting(){
  const line=(id,start,end,extra={})=>({id,speakerID:'a',speaker:'A',text:id,
    voices:[{id:'a',name:'A'}],recording:'resume.webm',start,end,...extra});
  return {id:'meeting',recordings:['start.webm','resume.webm'],recordingOffsets:{'resume.webm':10},
    speakers:[{id:'a',name:'A'},{id:'c',name:'C'}],
    lines:[line('A',10,15),line('B',15,21),line('long',25,44),line('C',45,48,{speakerID:'c',speaker:'C',voices:[]}),
      line('locked',48,52,{speakerLocked:true}),line('mixed',52,56,{overlap:true}),
      line('savedOverlap',56,61),line('unknown',61,64,{speakerID:'unknown'}),
      line('twoVoices',64,68,{voices:[{id:'a'},{id:'c'}]})],
    overlapPassages:[{recording:'resume.webm',start:56,end:57,tracks:[]}]};
}
const selection={source:'a',target:'',first:{id:'A',index:0},second:{id:'B',index:0}};
function preview(m,select=selection){
  const plan=planSplit(m,select);
  const results=['first','second','first','review','second'].map(decision=>({first:.75,second:.85,decision}));
  const rows=splitResult(plan,results);
  return {selection:select,stamp:plan.stamp,rows};
}
test('scope and anchored comparison include all aligned solo paragraphs and every long-paragraph window',()=>{
  const m=meeting(), rows=splitLines(m);
  assert.deepEqual(rows.map(r=>r.id),['A','B','long','C','locked']);
  const planned=planSplit(m,selection);
  assert.deepEqual(planned.request.anchors,[{index:1,start:0,end:5},{index:1,start:5,end:11}]);
  assert.equal(planned.request.spans.length,5);
  assert.deepEqual(planned.rows.map(r=>r.id),['A','B','long']);
  const result=preview(m).rows;
  assert.equal(result[0].canMove,false);
  assert.equal(result[1].canMove,true);
  assert.equal(result[2].decision,'review');assert.equal(result[2].canMove,false);
  assert.throws(()=>planSplit(m,{...selection,second:{id:'A',index:0}}));
  assert.throws(()=>planSplit(m,{...selection,second:{id:'locked',index:0}}));
  assert.throws(()=>splitResult(planned,[]));
  assert.equal(planSplit(m,{...selection,target:'c',second:{id:'C',index:0}}).request.anchors[1].start,35);
});
test('scoped split persists through JSON, preserves text edits and other voices, and undo rolls back only chosen labels',async()=>{
  let m=meeting();
  const previous=structuredClone(m), plan=preview(m);
  const fail=()=>Promise.reject(Error('storage')), save=async()=>{};
  await assert.rejects(applySplit(m,plan,['B'],'B',fail),/storage/);
  assert.deepEqual(m,previous);
  await assert.rejects(applySplit(m,plan,['unknown'],'B',save));
  await assert.rejects(applySplit(m,plan,['A'],'B',save));
  await applySplit(m,plan,['B'],'B',save);
  m=JSON.parse(JSON.stringify(m));
  assert.equal(m.lines[1].speaker,'B');
  assert.equal(m.speakers[2].localSplit,true);
  assert.deepEqual(m.lines.slice(2),previous.lines.slice(2));
  assert.deepEqual(m.overlapPassages,previous.overlapPassages);
  m.lines[1].text='edited text';
  await assert.rejects(undoSplit(m,fail),/storage/);
  assert.equal(m.lines[1].speaker,'B');
  await undoSplit(m,save);
  assert.deepEqual(m.lines[1],{...previous.lines[1],text:'edited text'});
  assert.deepEqual(m.speakers,previous.speakers);
  assert.equal(m.speakerSplits.length,0);
});
test('stale previews, existing destination, and subsequent manual attribution are respected',async()=>{
  const m=meeting(), save=async()=>{};
  const plan=preview(m,{...selection,target:'c',second:{id:'C',index:0}});
  m.overlapPassages.push({recording:'resume.webm',start:16,end:18});
  await assert.rejects(applySplit(m,plan,['B'],'',save));
  m.overlapPassages.pop();
  await applySplit(m,plan,['B'],'',save);
  assert.equal(m.lines[1].speakerID,'c');
  assert.equal(m.speakers.length,2);
  m.lines[1].speakerLocked=true;
  await undoSplit(m,save);
  assert.equal(m.lines[1].speakerID,'c');
});
test('listener can correct just the selected utterance without a second clean reference',async()=>{
  const m=meeting(),save=async()=>{};m.lines[1].end=m.lines[1].start+1;
  await manualSplit(m,'a','B','','B',save);
  assert.equal(m.lines[1].speaker,'B');
  assert.equal(m.lines[2].speaker,'A');
  assert.equal(splitLines(m).find(row=>row.id==='B').locked,true);
  await assert.rejects(manualSplit(m,'a','locked','c','',save));
  await undoSplit(m,save);assert.equal(m.lines[1].speaker,'A');
});

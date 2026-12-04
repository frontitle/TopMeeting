const {test}=require('node:test');
const assert=require('node:assert/strict');
const {transcriptTimeline}=require('../src/transcript-timeline.js');
const {transcriptText,summaryInput,hasCurrentSummary}=require('../src/domain.cjs');
function meeting(){
  const recording='resume.webm';
  return {id:'m',recordings:['old.webm',recording],speakers:[{id:'lin',name:'林悦'}],
    lines:[{id:'before',start:40,end:45,recording,speaker:'顾言',text:'议程'},
      {id:'mixed',start:46.2,end:47.9,recording,speaker:'顾言',text:'这个可以！'},
      {id:'after',start:51,end:52,recording,speaker:'林悦',text:'下一项'}],
    overlapPassages:[{id:'clip',recording,start:46,end:48,draft:true,
      participants:[{name:'张三'},{name:'李四'}],tracks:[
        {speakerID:'lin',text:'上文 这个可以 下文',timelineText:'这个可以',audio:'stem-a'},
        {text:'这周同步',timelineText:'这周同步',audio:'stem-b'}]}]};
}
const lines=m=>transcriptTimeline(m).filter(entry=>entry.line).map(entry=>entry.line);
test('supported stems interleave with source rows, keep identities distinct from pair markers, and replay idempotently',()=>{
  const m=meeting(),p=m.overlapPassages[0];
  m.overlapPassages.push({...p}); // duplicate delivered review
  const snapshot=JSON.stringify(m),a=lines(m);
  assert.deepEqual(a.map(l=>l.text),['议程','这个可以','这周同步','下一项']);
  assert.equal(a[1].speaker,'林悦');assert.match(a[2].speaker,/声音 B.*待确认/);
  assert.equal(a[1].recovery.track.audio,'stem-a');assert.equal(a[2].start,46);
  assert.deepEqual(a.map(l=>l.id),lines(JSON.parse(snapshot)).map(l=>l.id));
  assert.deepEqual(transcriptTimeline(m).find(e=>e.kind==='review').originals.map(l=>l.id),['mixed']);
  assert.equal(JSON.stringify(m),snapshot);
});
test('uncertain, excluded and empty stems remain archived; approved text rejoins original slot without model padding',()=>{
  const m=meeting(),p=m.overlapPassages[0];
  p.draft=false;
  assert.deepEqual(lines(m).map(l=>l.id),['before','mixed','after']);
  p.tracks[1].textConfirmed=true;
  assert.deepEqual(lines(m).map(l=>l.text),['议程','这周同步','这个可以！','下一项']);
  const text=transcriptText(m);
  assert.ok(text.indexOf('这周同步')<text.indexOf('下一项'));
  assert.ok(!text.includes('上文') && text.includes('张三 + 李四'));
  p.tracks[1].excluded=true;
  assert.ok(!transcriptText(m).includes('这周同步'));
  p.draft=true;p.tracks[0].timelineText='';
  assert.deepEqual(lines(m).map(l=>l.id),['before','mixed','after']);
});
test('only entire duplicates in the same recording fold, never swallowing a longer or edited statement',()=>{
  for(const patch of [{textEdited:true},{speakerLocked:true},{recording:'old.webm'},{start:42},{end:51},{text:'前面还有一句，这个可以。'}]){
    const m=meeting();Object.assign(m.lines[1],patch);
    assert.ok(lines(m).some(l=>l.id==='mixed'));
  }
  const m=meeting();m.overlapPassages[0].tracks[0].text='这个可以';m.overlapPassages[0].tracks[0].textConfirmed=true;
  assert.equal((transcriptText(m).match(/这个可以/g)||[]).length,1);
  assert.ok(!transcriptText(m).includes('这周同步'));
  const config={base:'http://localhost',model:'test'},prior=summaryInput(m,config,'prior');
  m.notes='已有纪要';m.signature=prior.signature;
  assert.equal(hasCurrentSummary(m,config,summaryInput(m,config).signature),true);
});

test('each stem rejoins at its own token time between neighboring transcript turns',()=>{
  const m=meeting(),[a,b]=m.overlapPassages[0].tracks;
  Object.assign(a,{start:47.2,end:47.9});Object.assign(b,{start:46.3,end:47.4});
  m.lines.splice(2,0,{id:'between',recording:'resume.webm',start:46.9,end:47.1,text:'等下'});
  assert.deepEqual(lines(m).map(l=>[l.id,l.start]),[
    ['before',40],['overlap:clip:1',46.3],['between',46.9],['overlap:clip:0',47.2],['after',51]
  ]);
  a.end=80;
  assert.equal(lines(m).find(l=>l.recovery?.index===0).start,46);
});

const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs/promises'), os=require('node:os'),path=require('node:path');
const {OverlapReview}=require('../src/overlap-review.cjs');
const {separatedTranscript}=require('../src/domain.cjs');

test('joint speaker labels preserve both unverified transcripts, timestamps and archived tracks',async()=>{
  const tracks=[{text:'草稿甲',speakerID:'a'},{text:'草稿乙',speakerID:'b'}];
  const passage={id:'p',start:167.26,end:170.9,tracks:structuredClone(tracks)};
  const meeting={id:'m',speakers:[{id:'a',name:'甲'}],overlapPassages:[passage]};
  let fail=false;
  const review=new OverlapReview('.',null,async()=>{if(fail)throw Error('write failure');},()=>{});
  assert.equal(separatedTranscript(meeting,{confirmedOnly:true}),'');
  await assert.rejects(review.labelPair(meeting,'p',['甲','甲']),/不同/);
  await review.labelPair(meeting,'p',['甲','乙']);
  assert.deepEqual(passage.participants,[{id:'a',name:'甲'},{id:'name:乙',name:'乙'}]);
  const exported=separatedTranscript(JSON.parse(JSON.stringify(meeting)),{confirmedOnly:true});
  assert.match(exported,/02:47\.26–02:50\.90.*甲 \+ 乙 同时发言/);
  assert.doesNotMatch(exported,/草稿/);
  fail=true;
  await assert.rejects(review.labelPair(meeting,'p',null),/write failure/);
  assert.equal(passage.participants.length,2);
  fail=false;
  await review.labelPair(meeting,'p',null);
  assert.equal(separatedTranscript(meeting,{confirmedOnly:true}),'');
  assert.deepEqual(passage.tracks,tracks);
  await review.labelPair(meeting,'p',['甲','乙']);
  await review.dismiss(meeting,'p');
  assert.equal(meeting.overlapPassages[0].participants.length,2);
  assert.deepEqual(meeting.overlapPassages[0].tracks,[]);
  await review.labelPair(meeting,'p',null);
  assert.deepEqual(meeting.overlapPassages,[]);
});

test('review checkpoints each recording, retries failed commits and prunes only dismissed stems',async t=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-test-'));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const calls=[],notifications=[],m={id:'fixture',recordings:['a.webm','b.webm'],lines:[]};
  let fail=true;
  const speech={recover:async(_id,file,temp)=>{
    assert.equal(m.id,_id);
    calls.push(path.basename(file));
    await fs.mkdir(path.join(temp,'accepted'));
    for(const name of ['0-0.flac','0-1.flac'])await fs.writeFile(path.join(temp,'accepted',name),'fLaC');
    return {version:1,duration:7,regions:[{start:1,end:2,draft:false,
      tracks:[{audio:'0-0.flac',text:'hello'},{audio:'0-1.flac',text:''}]}]};
  }};
  const service=new OverlapReview(root,speech,async()=>{if(fail&&calls.length===2)throw Error('disk');},id=>notifications.push(id));
  await service.initialize();
  const job=service.run(m);assert.equal(job,service.run(m));
  await assert.rejects(job,/disk/);
  assert.equal(m.overlapPassages.length,1);assert.equal(service.status.get(m.id).phase,'failed');
  assert.equal((await fs.readdir(service.archive)).length,1);
  fail=false;await service.run(m);
  assert.deepEqual(calls,['a.webm','b.webm','b.webm']);
  assert.deepEqual(m.overlapPassages.map(p=>p.start),[1,8]);
  assert.equal(service.status.get(m.id).phase,'done');assert.ok(notifications.length>=4);
  assert.deepEqual(await fs.readdir(service.scratch),[]);
  const [a,b]=m.overlapPassages;
  assert.equal(Buffer.from(await service.read(b.tracks[1])).toString(),'fLaC');
  await service.dismiss(m,a.id);await assert.rejects(service.read(a.tracks[0]),/ENOENT/);
  await service.run(m);assert.equal(m.overlapPassages.length,1);assert.equal(calls.length,3);
  await service.initialize([m]);assert.equal(Buffer.from(await service.read(b.tracks[0])).toString(),'fLaC');
  await service.remove(m,[]);assert.deepEqual(await fs.readdir(service.archive),[]);
  assert.deepEqual(m.recordings,['a.webm','b.webm']);
});

test('resumed recording context uses two unique manually assigned solo anchors',async t=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-anchors-'));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const file='resumed.webm',anchor=(start,end,id='verified')=>({start,end,recording:file,speakerID:id,speakerLocked:true});
  const m={id:'m',recordings:['old.webm',file],recordingOffsets:{[file]:50},
    lines:[anchor(5,7,'wrong-offset'),anchor(10,12,'wrong-offset'),anchor(55,57),anchor(60,62)]};
  const speech={recover:async(_m,_a,scratch)=>{
    const output=path.join(scratch,'accepted');await fs.mkdir(output);
    for(const name of ['0-0.flac','0-1.flac'])await fs.writeFile(path.join(output,name),'fLaC');
    return {version:1,duration:14,regions:[{start:7.5,end:9,tracks:[
      {text:'hello',audio:'0-0.flac',speakerID:null,start:7.8,end:8.7,context:[6,11]},
      {text:'there',audio:'0-1.flac',speakerID:null,start:8.4,end:15}
    ]}]};
  }};
  const review=new OverlapReview(root,speech,async()=>{},()=>{});await review.initialize();await review.run(m,file);
  const {applyContextIdentity}=require('../src/overlap-review.cjs');
  const p=m.overlapPassages[0],track=p.tracks[0];
  assert.equal(track.start,57.8);assert.equal(track.end,58.7);assert.equal(p.tracks[1].start,undefined);
  assert.deepEqual(track.context,[56,61]);assert.equal(track.speakerID,'verified');assert.equal(p.tracks[1].speakerID,null);
  for(const patch of [{overlap:true},{voices:[{id:'other'}]},{speakerLocked:false},{speakerID:'other'}]){
    Object.assign(m.lines[3],patch);applyContextIdentity(m,p);assert.equal(track.speakerID,null);
    m.lines[3]=anchor(60,62);applyContextIdentity(m,p);assert.equal(track.speakerID,'verified');
  }
  m.lines.push(anchor(60,62));applyContextIdentity(m,p);assert.equal(track.speakerID,null);
  track.speakerID='manual';track.nameConfirmed=true;applyContextIdentity(m,p);assert.equal(track.speakerID,'manual');
});

test('new manual evidence refreshes only identical archived tracks and keeps corrections and dismissals',async t=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-refresh-'));
 t.after(()=>fs.rm(root,{recursive:true,force:true}));
 const m={id:'m',recordings:['a.webm'],lines:[]},flags=[];
 const speech={recover:async(_id,_file,temp,_signal,context)=>{
   flags.push(context);const out=path.join(temp,'accepted');await fs.mkdir(out);
   for(const [i,name] of ['0-0.flac','0-1.flac'].entries())await fs.writeFile(path.join(out,name),'fLaC'+i);
   return {version:1,duration:12,regions:[{start:4,end:6,tracks:[
     {audio:'0-0.flac',text:'original',...(context?{context:[2,9]}:{})},{audio:'0-1.flac',text:'other'}
   ]}]};
 }};
 const review=new OverlapReview(root,speech,async()=>{},()=>{});await review.initialize();await review.run(m);
 const track=m.overlapPassages[0].tracks[0],audio=track.audio;track.text='human correction';track.textConfirmed=true;
 m.lines=[{start:0,end:4,speakerLocked:true,speakerID:'human'},{start:7,end:10,speakerLocked:true,speakerID:'human'}];
 await review.run(m);
 const restored=m.overlapPassages[0].tracks[0];
 assert.equal(restored.speakerID,'human');assert.equal(restored.text,'human correction');assert.equal(restored.audio,audio);
 await review.dismiss(m,m.overlapPassages[0].id);await review.run(m);
 assert.deepEqual(flags,[false,true]);assert.equal(m.overlapPassages.length,0);
});

test('active cancellation releases scratch and makes a new attempt possible',async t=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-cancel-'));
 t.after(()=>fs.rm(root,{recursive:true,force:true}));
 let started;const ready=new Promise(done=>{started=done;});
 const m={id:'m',lines:[],recordings:['a.webm']};
 const speech={recover:(_m,_file,_temp,signal)=>new Promise((_done,reject)=>{
   signal.addEventListener('abort',()=>reject(Error('stopped')),{once:true});started();
 })};
 const review=new OverlapReview(root,speech,async()=>{},()=>{});await review.initialize();
 const job=review.run(m);await ready;review.cancel(m.id);await assert.rejects(job,/取消/);
 assert.equal(review.status.get(m.id).phase,'cancelled');assert.deepEqual(await fs.readdir(review.scratch),[]);
 speech.recover=async()=>({version:1,duration:3,regions:[]});await review.run(m);
 assert.equal(m.overlapReviews['a.webm'].duration,3);
});

test('a waiting review can be cancelled without waiting for another long meeting',async t=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-queue-'));t.after(()=>fs.rm(root,{recursive:true,force:true}));
 let complete;const paused=new Promise(resolve=>{complete=resolve;});
 const calls=[],speech={recover:async id=>{calls.push(id);if(id==='first')await paused;return {version:1,duration:4,regions:[]};}};
 const review=new OverlapReview(root,speech,async()=>{},()=>{});await review.initialize();
 const meeting=id=>({id,recordings:[id+'.webm'],lines:[]});
 const first=review.run(meeting('first')),second=meeting('second'),job=review.run(second);
 review.cancel(second.id);await assert.rejects(job,/取消/);assert.equal(review.jobs.has(second.id),false);
 const retry=review.run(second);complete();await first;await retry;
 assert.deepEqual(calls,['first','second']);
});

test('a review only opens sealed takes while the same meeting is resumed',async t=>{
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'review-resume-'));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  let entered,release;
  const started=new Promise(resolve=>{entered=resolve;});
  const gate=new Promise(resolve=>{release=resolve;});
  const calls=[],speech={recover:async(_id,file)=>{
    calls.push(path.basename(file));
    if(calls.length===1){entered();await gate;}
    return {version:1,duration:4,regions:[]};
  }};
  const review=new OverlapReview(root,speech,async()=>{},()=>{});
  await review.initialize();
  const m={id:'retained',recordings:['a.webm'],lines:[]};
  const first=review.run(m);await started;
  m.recordings.push('b.webm'); // still open while a.webm is being reviewed
  const second=review.run(m,'b.webm'); // recorder sealed it
  m.recordings.push('c.webm'); // another take is live
  release();await Promise.all([first,second]);
  assert.deepEqual(calls,['a.webm','b.webm']);
  assert.deepEqual(Object.keys(m.overlapReviews),['a.webm','b.webm']);
});

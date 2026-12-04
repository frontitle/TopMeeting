const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs/promises'),os=require('node:os'),path=require('node:path');
const {Participants}=require('../src/participants.cjs');
const {summaryInput}=require('../src/domain.cjs');

async function directory(t){
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'topmeeting-people-'));
  t.after(()=>fs.rm(root,{recursive:true,force:true}));
  const book=new Participants(root);await book.load();
  return book;
}
function meeting(id,date,speaker='同名'){
  return {id,title:id,date,recordings:[],lines:[{id:'first',speaker,text:'开场'}]};
}
test('legacy text names and anonymous clusters stay distinct while stable worker profiles connect meetings',async t=>{
  const book=await directory(t),one=meeting('one','2025-01-01'),two=meeting('two','2025-01-02');
  const old=meeting('trash','2020-01-01','已删除姓名');old.deletedAt='2025-01-01';
  for(const m of [one,two]){
    m.speakers=[{id:'employee',name:'方军',named:true},{id:'guest-1',name:'说话人 5'}];
    m.lines.push({id:'silent',speakerID:'guest-1',speaker:'说话人 5',text:'嗯'});
    m.lines.push({id:'worker',speakerID:'employee',speaker:'方军',text:'继续'});
    book.apply(m);
  }
  const meetings=[one,two,old],found=book.list(meetings);
  assert.equal(found.length,3);
  assert.notEqual(one.lines[0].personID,two.lines[0].personID);
  assert.deepEqual(found.find(p=>p.id==='employee').meetingIDs,['two','one']);
  assert.equal(found.find(p=>p.id==='employee').lastMeetingAt,'2025-01-02T00:00:00.000Z');
  assert.equal(one.lines[1].personID,undefined);
  assert.equal(found.some(p=>p.name==='已删除姓名'),false);
});
test('explicit rename, favorite and merge survive restart, preserve same-name people and do not modify trash',async t=>{
  const book=await directory(t),a=await book.create(' 王迪 '),b=await book.create('王迪');
  const x=meeting('x','2026-06-01'),y=meeting('y','2026-06-02'),removed=meeting('archived','2026-06-03','王迪');
  x.lines[0].personID=a;y.lines[0].personID=b;removed.lines[0].personID=a;removed.deletedAt='yesterday';
  const before=structuredClone(removed),meetings=[x,y,removed];
  await Promise.all([book.edit(meetings,a,{favorite:true}),book.edit(meetings,b,{name:'新姓名'})]);
  assert.equal(book.list(meetings).length,2);
  assert.equal(book.list(meetings).find(p=>p.id===a).name,'王迪');
  await book.merge(meetings,a,b);
  await assert.rejects(book.edit(meetings,a,{name:'旧按钮'}),/重新选择/);
  for(const m of meetings)book.apply(m);
  assert.deepEqual(removed,before);
  const fresh=new Participants(book.directory);await fresh.load();
  assert.deepEqual(fresh.list(meetings),[{id:b,name:'新姓名',favorite:true,hasVoiceprint:false,
    meetingIDs:['y','x'],lastMeetingAt:'2026-06-02T00:00:00.000Z'}]);
  removed.deletedAt=null;fresh.apply(removed);
  assert.equal(removed.lines[0].personID,b);assert.equal(removed.lines[0].speaker,'新姓名');
  const exported=JSON.parse(await fs.readFile(book.file));assert.equal(exported.aliases[a],b);
});
test('worker IDs and legacy favorites are migrated; biometric samples stay out of IPC results',async t=>{
  const book=await directory(t);
  const profile='60779e8d-7e94-4564-8075-be5246ab8d0d',other='452854be-0778-4870-9745-e858b0f5276b';
  await fs.writeFile(path.join(book.directory,'people.json'),JSON.stringify([{id:other,name:'同名',favorite:true}]));
  await fs.writeFile(path.join(book.directory,'voice-profiles.json'),JSON.stringify({
    profiles:[{id:profile,name:'同名',exemplars:[[0.1234567,0.8765432]]}],
    profileAliases:{retired:profile},sessions:{m:{aliases:{'guest-old':'retired'}}}}));
  const index=new Participants(book.directory);await index.load();await index.loadProfiles();
  const m=meeting('m','2026-05-01','说话人 1');m.lines[0].speakerID='guest-old';
  index.apply(m);const data=index.list([m]);
  assert.equal(m.lines[0].personID,profile);assert.equal(m.lines[0].speaker,'同名');
  assert.equal(data.length,2);
  assert.equal(data.find(p=>p.id===profile).hasVoiceprint,true);
  assert.equal(data.find(p=>p.id===other).favorite,true);
  assert.ok(!JSON.stringify(data).includes('0.1234567'));
});
test('corrupt directory is preserved and cannot be overwritten by creation or favorite changes',async t=>{
  const book=await directory(t);await fs.writeFile(book.file,'damaged');
  const fresh=new Participants(book.directory);
  await assert.rejects(fresh.load());await assert.rejects(fresh.create('姓名'),/保留/);
  assert.equal(await fs.readFile(book.file,'utf8'),'damaged');
});
test('merged roster presents one person and preserves each acoustic ID for later split or review',async t=>{
  const book=await directory(t),m=meeting('room','2026-02-01');
  m.speakers=[{id:'primary',name:'甲',named:true},{id:'duplicate',name:'甲甲',named:true}];
  m.lines=[{id:'utterance',speaker:'甲',speakerID:'primary',text:'会议',voices:structuredClone(m.speakers)}];
  book.apply(m);await book.merge([m],'duplicate','primary');book.apply(m);
  assert.equal(book.view(m).speakers.length,1);assert.equal(book.view(m).lines[0].voices.length,1);
  assert.deepEqual(m.lines[0].voices.map(v=>v.id),['primary','duplicate']);
  assert.deepEqual(book.list([m])[0].meetingIDs,['room']);
});
test('a restored note with no historical line ID retains its stable person and respects external edits',async t=>{
  const book=await directory(t),m=meeting('old','2026-02-01');
  delete m.lines[0].id;
  const id=book.list([m])[0].id;
  book.apply(m);assert.equal(m.lines[0].personID,id);assert.ok(m.lines[0].id);
  await book.edit([m],id,{favorite:true});
  const external=JSON.stringify({version:1,people:{},aliases:{}});
  await fs.writeFile(book.file,external);
  await assert.rejects(book.edit([m],id,{name:'改名'}),/其他位置/);
  assert.equal(await fs.readFile(book.file,'utf8'),external);
});
test('library project stays local and changes neither request nor summary cache',()=>{
  const m=meeting('m','2026-01-01'),model={base:'http://localhost',model:'agent'};
  const before=summaryInput(m,model);m.project='Only for the local library';
  assert.deepEqual(summaryInput(m,model),before);
});

const {test}=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs/promises'),os=require('node:os'),path=require('node:path');
const {MeetingPurge}=require('../src/meeting-purge.cjs');
test('permanent removal survives cleanup interruption and protects shared recordings',async t=>{
 const root=await fs.mkdtemp(path.join(os.tmpdir(),'meeting-purge-'));
 t.after(()=>fs.rm(root,{recursive:true,force:true}));
 const deleted={id:'gone',recordings:['a.webm','shared.webm']},kept={id:'kept',recordings:['shared.webm']};
 const meetings=[deleted,kept];
 await fs.mkdir(path.join(root,'audio'));for(const name of deleted.recordings)await fs.writeFile(path.join(root,'audio',name),'audio');
 let interrupted=true;
 const purge=new MeetingPurge(root,{forget:async()=>{}},{remove:async()=>{if(interrupted)throw Error('locked');}});
 await assert.rejects(purge.erase(deleted,meetings,async()=>{throw Error('metadata');}),/metadata/);
 assert.equal(meetings.length,2);assert.deepEqual(await fs.readdir(purge.directory),[]);
 await assert.rejects(purge.erase(deleted,meetings,async()=>{}),/locked/);
 assert.equal(meetings.length,1);assert.equal((await fs.readdir(purge.directory)).length,1);
 interrupted=false;await purge.resume(meetings);
 assert.deepEqual(await fs.readdir(purge.directory),[]);assert.deepEqual(await fs.readdir(purge.audio),['shared.webm']);
});

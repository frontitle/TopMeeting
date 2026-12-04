const fs=require('node:fs/promises'), path=require('node:path');
const {randomUUID}=require('node:crypto');
const {replace}=require('./atomic-file.cjs');

// A receipt records the user's confirmed removal, so an interrupted disk write
// can finish without guessing whether stray original recordings should be kept.
class MeetingPurge {
  constructor(root,storage,reviews){
    this.directory=path.join(root,'pending-removal');
    this.audio=path.join(root,'audio');
    this.storage=storage;
    this.reviews=reviews;
  }

  async finish(receipt,meetings){
    const data=JSON.parse(await fs.readFile(receipt,'utf8'));
    if(!meetings.some(m=>m.id===data.id)){
      await this.storage.forget(data.id);
      const kept=new Set(meetings.flatMap(m=>m.recordings));
      for(const file of data.recordings){
        if(typeof file==='string' && /^[a-zA-Z0-9_-]+\.webm$/i.test(file) && !kept.has(file))
          await fs.rm(path.join(this.audio,file),{force:true});
      }
      await this.reviews.remove({id:data.id,overlapPassages:[{tracks:data.audio.map(audio=>({audio}))}]},meetings);
    }
    await fs.rm(receipt,{force:true});
  }

  async resume(meetings){
    await fs.mkdir(this.directory,{recursive:true});
    for(const name of await fs.readdir(this.directory))
      if(/^[0-9a-f-]{36}\.json$/.test(name))await this.finish(path.join(this.directory,name),meetings);
  }

  async erase(m,meetings,persist){
    await fs.mkdir(this.directory,{recursive:true});
    const receipt=path.join(this.directory,randomUUID()+'.json');
    const audio=(m.overlapPassages||[]).flatMap(p=>(p.tracks||[]).map(t=>t.audio).filter(Boolean));
    await replace(receipt,JSON.stringify({id:m.id,recordings:m.recordings,audio}));
    const index=meetings.indexOf(m);
    if(index<0){await fs.rm(receipt,{force:true});return;}
    meetings.splice(index,1);
    try{await persist();}catch(error){
      meetings.splice(index,0,m);
      await fs.rm(receipt,{force:true});
      throw error;
    }
    await this.finish(receipt,meetings);
  }
}
module.exports={MeetingPurge};

const fs=require('node:fs/promises');
const path=require('node:path');
const {createHash,randomUUID}=require('node:crypto');
const {replace}=require('./atomic-file.cjs');

const automatic=/^(?:未知说话人|未知|未标记|待确认|unknown|speaker\s*\d+|说话人\s*\d+|声音\s*[A-Z](?:\s*[·（(].*)?)$/iu;
const validKey=id=>typeof id==='string' && id.length>0 && id.length<=256 && !Object.hasOwn(Object.prototype,id);
const uuid=/^[a-f\d]{8}-[a-f\d]{4}-[a-f\d]{4}-[a-f\d]{4}-[a-f\d]{12}$/i;
function nameOf(value){
  if(typeof value!=='string' || !value.trim() || [...value.trim()].length>60)throw new Error('请输入 1–60 个字的姓名');
  return value.trim();
}
function scopedID(...parts){
  // A legacy display name has no identity semantics. Anchor it to its actual
  // meeting and source record, never to the spelling of the name.
  const bytes=createHash('sha256').update(JSON.stringify(parts)).digest().subarray(0,16);
  bytes[6]=(bytes[6]&15)|80;bytes[8]=(bytes[8]&63)|128;
  const hex=bytes.toString('hex');
  return [hex.slice(0,8),hex.slice(8,12),hex.slice(12,16),hex.slice(16,20),hex.slice(20)].join('-');
}
function resolve(id,aliases){
  const seen=new Set();
  while(validKey(id) && Object.hasOwn(aliases,id)){
    if(seen.has(id))throw new Error('人员资料中的身份关联形成循环，已保留原件');
    seen.add(id);id=aliases[id];
  }
  return id;
}
async function readText(file){
  try{return await fs.readFile(file,'utf8');}
  catch(error){if(error.code==='ENOENT')return null;throw error;}
}
async function optional(file){const text=await readText(file);return text===null?null:JSON.parse(text);}

class Participants {
  constructor(directory){
    this.directory=directory;
    this.file=path.join(directory,'participants.json');
    this.data={version:1,people:{},aliases:{}};
    this.profiles=new Map();
    this.globalAliases={};
    this.sessionAliases=new Map();
    this.queue=Promise.resolve();this.ready=false;this.writes=0;this.last=null;
  }
  async load(){
    this.last=await readText(this.file);
    if(this.last!==null){
      const saved=JSON.parse(this.last);
      if(!saved || saved.version!==1 || !saved.people || typeof saved.people!=='object' || Array.isArray(saved.people) ||
        !saved.aliases || typeof saved.aliases!=='object' || Array.isArray(saved.aliases))throw Error('常用人员资料无法读取，已保留原件');
      for(const [id,person] of Object.entries(saved.people)){
        if(!validKey(id) || !person || typeof person.name!=='string' || !person.name.trim())throw Error('常用人员资料无效，已保留原件');
      }
      for(const [id,target] of Object.entries(saved.aliases)){
        if(!validKey(id) || !validKey(target) || !Object.hasOwn(saved.people,resolve(id,saved.aliases)))throw Error('人员合并记录无效，已保留原件');
      }
      this.data=saved;
    }else{
      const legacy=await optional(path.join(this.directory,'people.json'));
      if(Array.isArray(legacy)){
        for(const entry of legacy){
          if(!validKey(entry?.id) || !entry.name?.trim() || automatic.test(entry.name.trim()))continue;
          const id=uuid.test(entry.id)?entry.id:scopedID('legacy-contact',entry.id);
          this.data.people[id]={name:entry.name.trim(),favorite:entry.favorite===true || entry.starred===true};
        }
      }
    }
    this.ready=true;
  }
  async loadProfiles(){
    const saved=await optional(path.join(this.directory,'voice-profiles.json'));
    if(!saved)return;
    if(!Array.isArray(saved.profiles))throw Error('无法读取本机声纹资料');
    this.profiles.clear();
    for(const p of saved.profiles)if(validKey(p?.id) && typeof p.name==='string'){
      this.profiles.set(p.id,{name:p.name,hasVoiceprint:Boolean(p.exemplars?.length || p.embedding?.length)});
    }
    this.globalAliases=saved.profileAliases||{};
    this.sessionAliases=new Map(Object.entries(saved.sessions||{}).map(([id,session])=>[id,session.aliases||{}]));
  }
  updateProfiles(reply,meetingID){
    for(const p of reply.profiles||[])if(validKey(p.id)){
      this.profiles.set(p.id,{name:p.name,hasVoiceprint:p.seconds>0 || this.profiles.get(p.id)?.hasVoiceprint===true});
    }
    for(const [source,target] of Object.entries(reply.mappings||{})){
      if(this.profiles.has(source) && !reply.profiles?.some(person=>person.id===source)){
        this.globalAliases[source]=target;this.profiles.delete(source);
      }
    }
    this.sessionAliases.set(meetingID,reply.mappings||{});
  }
  canonical(id){return resolve(id,this.data.aliases);}
  speakerKey(m,id,named=false){
    if(!validKey(id) || id==='unknown')return null;
    const known=resolve(resolve(id,this.sessionAliases.get(m.id)||{}),this.globalAliases);
    const global=uuid.test(known) || named || this.profiles.has(known) || Object.hasOwn(this.data.people,known) || Object.hasOwn(this.data.aliases,known);
    return global && !/^(?:guest|split[:-]|manual:|name:)/.test(known)?known:scopedID(m.id,'speaker',known);
  }
  each(m,visit){
    if(m.deletedAt)return;
    const roster=new Map((m.speakers||[]).map(p=>[p.id,p]));
    const keys=new Map();
    const person=(item,nameKey,voiceID,named,fallback)=>{
      if(voiceID && !keys.has(voiceID))keys.set(voiceID,this.speakerKey(m,voiceID,named || roster.get(voiceID)?.named));
      const source=keys.get(voiceID);
      let id=source || item.personID || (fallback && scopedID(m.id,...fallback));
      if(!validKey(id))return;
      id=this.canonical(id);
      const record=this.data.people[id],profile=this.profiles.get(id),raw=item[nameKey] || roster.get(voiceID)?.name;
      const name=record?.name || profile?.name || raw;
      if(!name || (!record && !profile && automatic.test(name.trim())))return;
      visit(item,nameKey,id,name);
    };
    for(const p of roster.values())person(p,'name',p.id,p.named);
    for(const [i,line] of m.lines.entries()){
      person(line,'speaker',line.speakerID,line.namedIdentity,['line',line.id || scopedID(m.id,'legacy-line',i)]);
      for(const v of line.voices||[])person(v,'name',v.id,v.named);
    }
    for(const [i,p] of (m.overlapPassages||[]).entries()){
      for(const [j,t] of (p.tracks||[]).entries())person(t,'label',t.speakerID,false,['track',p.id??i,j]);
      for(const [j,actor] of (p.participants||[]).entries()){
        const raw=actor.id?.startsWith('name:')?null:actor.id;
        person(actor,'name',raw,false,['overlap-person',p.id??i,j]);
      }
    }
  }
  apply(m){
    if(m.deletedAt)return;
    for(const [i,line] of m.lines.entries())if(!line.id)line.id=scopedID(m.id,'legacy-line',i);
    this.each(m,(item,key,id,name)=>{item[key]=name;item.personID=id;});
  }
  view(m){
    if(m.deletedAt || !m.speakers?.length)return m;
    const seen=new Set();
    const speakers=m.speakers.filter(p=>{
      const id=p.personID || p.id;
      if(seen.has(id))return false;
      seen.add(id);return true;
    });
    if(speakers.length===m.speakers.length)return m;
    // Preserve the underlying acoustic IDs in the archive and split history.
    // The transcript and roster present an explicitly merged person once.
    return {...m,speakers,lines:m.lines.map(line=>{
      if(!line.voices?.length)return line;
      const shown=new Set(line.personID?[line.personID]:[]);
      return {...line,voices:line.voices.filter(v=>{
        if(v.id===line.speakerID)return true;
        const id=v.personID||v.id;
        if(shown.has(id))return false;
        shown.add(id);return true;
      })};
    })};
  }
  list(meetings){
    const entries=new Map();
    const add=(id,name)=>{
      id=this.canonical(id);
      if(!entries.has(id))entries.set(id,{id,name:this.data.people[id]?.name || this.profiles.get(id)?.name || name,
        favorite:this.data.people[id]?.favorite===true,hasVoiceprint:false,meetingIDs:[],lastMeetingAt:null});
      return entries.get(id);
    };
    for(const [id,p] of Object.entries(this.data.people))add(id,p.name);
    for(const [id,p] of this.profiles)add(id,p.name).hasVoiceprint ||= p.hasVoiceprint;
    for(const m of meetings.filter(m=>!m.deletedAt).sort((a,b)=>Date.parse(b.date)-Date.parse(a.date))){
      const seen=new Set();
      this.each(m,(_item,_key,id,name)=>{
        if(seen.has(id))return;
        seen.add(id);const entry=add(id,name);entry.meetingIDs.push(m.id);
        if(!entry.lastMeetingAt && Number.isFinite(Date.parse(m.date)))entry.lastMeetingAt=new Date(m.date).toISOString();
      });
    }
    return [...entries.values()].sort((a,b)=>Number(b.favorite)-Number(a.favorite) ||
      b.meetingIDs.length-a.meetingIDs.length || (b.lastMeetingAt||'').localeCompare(a.lastMeetingAt||'') ||
      a.name.localeCompare(b.name,'zh-CN') || a.id.localeCompare(b.id));
  }
  person(meetings,id){
    const person=this.list(meetings).find(p=>p.id===id);
    if(!person)throw Error('人员资料已更新，请重新选择');
    return person;
  }
  async remember(meetings,id){
    const person=this.person(meetings,id);
    if(!Object.hasOwn(this.data.people,id))await this.edit(meetings,id,{});
    return person;
  }
  write(change){
    this.writes++;
    const operation=this.queue.then(async()=>{
      if(!this.ready)throw Error('常用人员资料无法读取，原件已保留');
      const next=structuredClone(this.data),result=change(next);
      if(await readText(this.file)!==this.last)throw Error('人员目录已在其他位置更新，请重新打开客户端');
      const text=JSON.stringify(next);
      await replace(this.file,text);
      this.last=text;
      this.data=next;return result;
    }).finally(()=>{this.writes--;});
    this.queue=operation.catch(()=>{});
    return operation;
  }
  create(name){
    name=nameOf(name);
    return this.write(next=>{const id=randomUUID();next.people[id]={name,favorite:false};return id;});
  }
  edit(meetings,id,{name,favorite}){
    return this.write(next=>{
      const person=this.person(meetings,id);
      next.people[id]={name:name===undefined?person.name:nameOf(name),favorite:favorite===undefined?person.favorite:favorite===true};
      return id;
    });
  }
  merge(meetings,source,target){
    this.person(meetings,source);
    return this.link(meetings,source,target);
  }
  link(meetings,source,target){
    return this.write(next=>{
      const b=this.person(meetings,target);
      if(source===target)throw Error('请选择另一个人');
      if(!validKey(source) || this.canonical(source)!==source)throw Error('人员资料已更新，请重新选择');
      next.people[target]={name:b.name,favorite:next.people[source]?.favorite===true || b.favorite};
      delete next.people[source];next.aliases[source]=target;
      for(const key of Object.keys(next.aliases))next.aliases[key]=resolve(key,next.aliases);
      return target;
    });
  }
}
module.exports={Participants,nameOf};

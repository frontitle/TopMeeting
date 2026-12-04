const fs = require('node:fs/promises');
const path = require('node:path');
const {randomUUID} = require('node:crypto');

const version = 1;
function timestamp(value) { return Number.isFinite(value) && value >= 0; }

function applyContextIdentity(meeting, passage) {
  const belongs=line=>line.recording===passage.recording || (!line.recording && meeting.recordings.length===1);
  const lines=meeting.lines.filter(belongs);
  for(const track of passage.tracks) {
    if(track.nameConfirmed || (track.speakerID && !track.contextMatched) || track.context?.length!==2)continue;
    const ids=track.context.map(time=>{
      const at=lines.filter(l=>timestamp(l.start) && timestamp(l.end) && l.start<=time && time<l.end);
      if(at.length!==1)return null;
      const l=at[0];
      if(!l.speakerLocked || l.overlap || !l.speakerID || l.speakerID==='unknown' ||
        l.voices?.some(v=>v.id!==l.speakerID))return null;
      return l.speakerID;
    });
    const id=ids[0] && ids[0]===ids[1]?ids[0]:null;
    const distinct=id && !passage.tracks.some(other=>other!==track && other.speakerID===id);
    if(distinct){
      track.label=(meeting.speakers||[]).find(person=>person.id===id)?.name || lines.find(l=>l.speakerLocked && l.speakerID===id)?.speaker;
    }else if(track.contextMatched)delete track.label;
    track.speakerID=distinct?id:null;
    track.contextMatched=Boolean(distinct);
  }
}

// Persist only complete results. Each file is independently resumable, even
// when a meeting was recorded across multiple sessions on an older release.
class OverlapReview {
  constructor(root, speech, persist, notify) {
    this.archive = path.join(root, 'overlap-audio');
    this.audio = path.join(root, 'audio');
    this.scratch = path.join(root, 'overlap-work');
    this.speech = speech;
    this.persist = persist;
    this.notify = notify;
    this.jobs = new Map();
    this.status = new Map();
    this.controllers = new Map();
    this.queue = Promise.resolve();
  }

  async initialize(meetings = []) {
    // The application holds its profile's single-instance lock.
    await fs.rm(this.scratch, {recursive:true, force:true});
    await fs.mkdir(this.scratch, {recursive:true});
    await fs.mkdir(this.archive, {recursive:true});
    await this.prune(meetings);
  }

  async prune(meetings) {
    const referenced=new Set(meetings.flatMap(m=>(m.overlapPassages||[]).flatMap(p=>(p.tracks||[]).map(t=>t.audio?.split('/')[0]))));
    for(const group of await fs.readdir(this.archive)){
      if(/^[0-9a-f-]{36}$/.test(group) && !referenced.has(group))await fs.rm(path.join(this.archive,group),{recursive:true,force:true});
    }
  }

  async remove(meeting, others) {
    const groups=m=>(m.overlapPassages||[]).flatMap(p=>(p.tracks||[]).map(t=>t.audio?.split('/')[0]));
    const retained=new Set(others.flatMap(groups));
    for(const id of new Set(groups(meeting))){
      if(/^[0-9a-f-]{36}$/.test(id) && !retained.has(id))await fs.rm(path.join(this.archive,id),{recursive:true,force:true});
    }
    this.status.delete(meeting.id);
  }

  async dismiss(meeting,id) {
    const old=meeting.overlapPassages || [];
    const passage=old.find(p=>p.id===id);
    if(!passage)return;
    meeting.overlapPassages=passage.participants?.length===2 && passage.tracks.length
      ? old.map(p=>p===passage?{...p,tracks:[]}:p)
      : old.filter(p=>p!==passage);
    try{await this.persist();}catch(error){meeting.overlapPassages=old;throw error;}
    for(const t of passage.tracks){
      if(/^[0-9a-f-]{36}\/\d+-[01]\.flac$/.test(t.audio || ''))await fs.rm(path.join(this.archive,t.audio),{force:true});
    }
  }

  async labelPair(meeting, passageID, names) {
    const passage = meeting.overlapPassages?.find(p=>p.id===passageID);
    if (!passage || meeting.deletedAt || this.jobs.has(meeting.id)) throw new Error('请重新打开可编辑的分轨片段');
    if (names===null && !passage.tracks.length) return this.dismiss(meeting,passageID);
    let pair;
    if (names !== null) {
      if (!Array.isArray(names) || names.length!==2) throw new Error('请选择两位不同的说话人');
      pair = names.map(value=>{
        const name = typeof value==='string' ? value.trim() : '';
        if (!name || name.length>60 || ['未标记','未知说话人'].includes(name)) throw new Error('请填写有效的姓名');
        const matches = (meeting.speakers||[]).filter(person=>person.name===name);
        if (matches.length>1) throw new Error('本场有同名的说话人，请先区分姓名');
        return {id:matches[0]?.id || 'name:'+name,name};
      });
      if (pair[0].id===pair[1].id) throw new Error('请选择两位不同的说话人');
    }
    const before = passage.participants;
    if (pair) passage.participants = pair;
    else delete passage.participants;
    try { await this.persist(); }
    catch (error) {
      if (passage.participants===pair) {
        if (before) passage.participants=before;
        else delete passage.participants;
      }
      throw error;
    }
  }

  async refreshContext(meeting, file, result, offset, temp) {
    const updated=[];
    for(const saved of meeting.overlapPassages || []){
      if(saved.recording!==file){updated.push(saved);continue;}
      const passage={...saved,tracks:saved.tracks.map(t=>({...t}))};
      updated.push(passage);
      const region=result.regions.find(r=>Math.abs(r.start+offset-passage.start)<0.01 && Math.abs(r.end+offset-passage.end)<0.01);
      if(!region)continue;
      for(const stem of region.tracks){
        if(!Array.isArray(stem.context) || stem.context.length!==2 || !stem.context.every(timestamp) ||
            stem.context[0]>=region.start || stem.context[1]<region.end || !/^\d+-[01]\.flac$/.test(stem.audio))continue;
        const newBytes=await fs.readFile(path.join(temp,'accepted',stem.audio));
        for(const original of passage.tracks){
          if(original.nameConfirmed || original.speakerID || !original.audio)continue;
          const oldBytes=await this.read(original);
          if(!newBytes.equals(oldBytes))continue;
          original.context=stem.context.map(value=>value+offset);
        }
      }
      applyContextIdentity(meeting,passage);
    }
    return updated;
  }

  async read(track) {
    if(!/^[0-9a-f-]{36}\/\d+-[01]\.flac$/.test(track?.audio || ''))throw new Error('此分轨没有可回听的原音');
    return new Uint8Array(await fs.readFile(path.join(this.archive,track.audio)));
  }

  async commitFile(meeting,file,offset,result,context,temp) {
    const group = randomUUID();
    const destination = path.join(this.archive,group);
    const passages = result.regions.map((r, i) => {
      if (!timestamp(r.start) || !timestamp(r.end) || r.end <= r.start || r.end > result.duration + 0.05 ||
          r.tracks?.length !== 2 || r.tracks.some((t,j) => typeof t?.text!=='string' || t.audio !== i+'-'+j+'.flac')) throw new Error('本地分轨时间或文字无效');
      const passage={id:file+':'+i, recording:file, draft:r.draft===true, start:offset+r.start, end:offset+r.end,
        tracks:r.tracks.map(t=>{
          const track={text:t.text,speakerID:t.speakerID||null,audio:group+'/'+t.audio};
          if(typeof t.timelineText==='string')track.timelineText=t.timelineText;
          if(timestamp(t.start) && timestamp(t.end) && t.start>=r.start && t.end>t.start && t.end<=r.end){
            track.start=offset+t.start;track.end=offset+t.end;
          }
          if(t.context?.length===2 && t.context.every(v=>timestamp(v)&&v<=result.duration) && t.context[0]<r.start && t.context[1]>=r.end)
            track.context=t.context.map(time=>time+offset);
          return track;
        })};
      applyContextIdentity(meeting,passage);
      return passage;
    });
    if(passages.length)await fs.rename(path.join(temp,'accepted'),destination);
    const old = meeting.overlapPassages, oldReviews = meeting.overlapReviews;
    meeting.overlapPassages = [...(old || []).filter(p=>p.recording !== file), ...passages].sort((a,b)=>a.start-b.start);
    meeting.overlapReviews = {...oldReviews, [file]:{version, offset, duration:result.duration,context}};
    try { await this.persist(); }
    catch (error) {
      meeting.overlapPassages = old;
      meeting.overlapReviews = oldReviews;
      await fs.rm(destination,{recursive:true,force:true});
      throw error;
    }
  }

  update(id, status) {
    this.status.set(id, status);
    this.notify(id);
  }

  cancel(id) {
    this.controllers.get(id)?.abort();
  }

  run(meeting, onlyFile) {
    const existing = this.jobs.get(meeting.id);
    if (existing) {
      if (!onlyFile) return existing;
      return existing.catch(()=>{}).then(()=>this.run(meeting,onlyFile));
    }
    if (meeting.deletedAt || !meeting.recordings.length) throw new Error('没有可复核的会议原音');
    // A later capture may already be appending audio to this meeting while this worker runs.
    const recordings = [...meeting.recordings];
    const controller=new AbortController();
    this.controllers.set(meeting.id,controller);
    let started=false, cancelWaiting;
    const cancelled=new Promise((_resolve,reject)=>{cancelWaiting=()=>{if(!started)reject(new Error('cancelled'));};});
    controller.signal.addEventListener('abort',cancelWaiting,{once:true});
    const work = this.queue.then(async () => {
      started=true;
      controller.signal.throwIfAborted();
      await fs.mkdir(this.scratch,{recursive:true});
      await fs.mkdir(this.archive,{recursive:true});
      let cursor = 0;
      for (const [index, file] of recordings.entries()) {
        controller.signal.throwIfAborted();
        const prior = meeting.overlapReviews?.[file];
        const savedOffset = meeting.recordingOffsets?.[file] ??
          meeting.lines.find(line => line.recording === file && timestamp(line.recordingOffset))?.recordingOffset;
        const offset = timestamp(savedOffset) ? savedOffset : cursor;
        if (onlyFile && file !== onlyFile) {
          if (prior) cursor = offset + prior.duration;
          continue;
        }
        const context=meeting.lines.some(l=>(l.recording===file || (!l.recording && meeting.recordings.length===1)) &&
          l.speakerLocked && l.speakerID && l.speakerID!=='unknown' && !l.overlap && !l.voices?.some(v=>v.id!==l.speakerID));
        const cached=prior?.version===version && timestamp(prior.duration) && prior.offset===offset;
        if (cached && (!context || prior.context)) {
          cursor = offset + prior.duration;
          continue;
        }
        this.update(meeting.id, {phase:'running', index:index + 1, total:recordings.length});
        if (!/^[a-zA-Z0-9_-]+\.webm$/i.test(file)) throw new Error('无效的会议录音');
        const temp = await fs.mkdtemp(path.join(this.scratch, 'review-'));
        try {
          const result = await this.speech.recover(meeting.id, path.join(this.audio, file), temp, controller.signal, context);
          controller.signal.throwIfAborted();
          if (result.version !== version || !timestamp(result.duration) || !Array.isArray(result.regions)) {
            throw new Error('本地分轨返回了无效的结果');
          }
          if(cached){
            // New manual labels can support previously anonymous tracks. Match
            // archived audio byte-for-byte; manual corrections and dismissals survive.
            const oldPassages=meeting.overlapPassages,oldContext=prior.context;
            meeting.overlapPassages=await this.refreshContext(meeting,file,result,offset,temp);
            prior.context=true;
            try{await this.persist();}catch(error){
              prior.context=oldContext;meeting.overlapPassages=oldPassages;
              throw error;
            }
            this.notify(meeting.id);
            cursor=offset+prior.duration;
            continue;
          }
          await this.commitFile(meeting,file,offset,result,context,temp);
          this.notify(meeting.id);
          cursor = offset + result.duration;
        } finally {
          await fs.rm(temp,{recursive:true,force:true});
        }
      }
      this.update(meeting.id, {phase:'done'});
      return meeting.overlapPassages?.length || 0;
    });
    // Only the calling window is released immediately for a waiting job. The
    // CPU queue remains serialized until the previous worker has really exited.
    this.queue=work.catch(()=>{});
    const operation=Promise.race([work,cancelled]).catch(error=>{
      if(controller.signal.aborted){
        this.update(meeting.id, {phase:'cancelled'});
        throw new Error('复核已取消，已完成的录音复核仍然保留');
      }
      this.update(meeting.id, {phase:'failed', message:error.message});
      throw error;
    }).finally(()=>{
      controller.signal.removeEventListener('abort',cancelWaiting);
      this.jobs.delete(meeting.id);
      this.controllers.delete(meeting.id);
    });
    this.jobs.set(meeting.id, operation);
    this.update(meeting.id, {phase:'queued'});
    return operation;
  }
}
module.exports = {OverlapReview,applyContextIdentity};

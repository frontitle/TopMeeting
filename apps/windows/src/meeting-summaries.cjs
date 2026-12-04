const {randomUUID}=require('node:crypto');
const {endpoint,summaryInput,hasCurrentSummary,readCompletion}=require('./domain.cjs');

class MeetingSummaries {
  constructor(save,notify,request=fetch){
    this.save=save;
    this.notify=notify;
    this.request=request;
    this.status=new Map();
    this.jobs=new Map();
  }

  resume(id){
    // A final request already in flight now covers an earlier part of the
    // meeting. Keep its notes and let the next stop request the full meeting.
    const job=this.jobs.get(id);
    if(job)job.live=true;
  }

  run(meeting,config,{live=false,prepare}={}){
    const id=meeting.id,active=this.jobs.get(id);
    if(active){
      if(live || !active.live)return active.promise;
      // A final request must reconsider the last material, even when the
      // earlier live request fails. All end-of-meeting callers share this job.
      if(!active.final)active.final=active.promise.catch(()=>{}).then(()=>this.run(meeting,config,{prepare}));
      return active.final;
    }
    const job={live};
    const promise=Promise.resolve().then(async()=>{
      await prepare?.();
      return this.generate(meeting,config,job);
    }).finally(()=>this.jobs.delete(id));
    job.promise=promise;
    this.jobs.set(id,job);
    return promise;
  }

  async generate(meeting,config,job={}){
    const {body,signature}=summaryInput(meeting,config);
    const submittedLines=meeting.lines.length;
    if(hasCurrentSummary(meeting,config,signature)){
      this.status.delete(meeting.id);
      return meeting;
    }
    const id=meeting.id,runID=randomUUID();
    const url=endpoint(config.base,'chat/completions');
    const state={runID,phase:'requesting'};
    const publish=(phase,extra={})=>{
      state.phase=phase;
      this.notify({id,runID,phase,...extra});
    };
    this.status.set(id,state);
    try{
      publish('requesting');
      const response=await this.request(url,{
        method:'POST',redirect:'error',signal:AbortSignal.timeout(300000),
        headers:{'Content-Type':'application/json',...(config.token?{Authorization:'Bearer '+config.token}:{})},
        body:JSON.stringify(body)
      });
      const notes=await readCompletion(response,delta=>{
        state.text=(state.text||'')+delta;
        publish('receiving',{delta,length:state.text.length});
      });
      // The microphone keeps appending completed paragraphs during a live
      // request. Corrections to material already submitted invalidate it.
      const originalInput=job.live?{...meeting,lines:meeting.lines.slice(0,submittedLines)}:meeting;
      if(signature!==summaryInput(originalInput,config).signature)throw new Error('实录已有修改，请重新生成纪要');
      await this.save({meeting,notes,signature});
      delete state.text;
      publish('saved');
      return meeting;
    }catch(error){
      delete state.text;
      state.message=error.message;
      publish('failed',{message:state.message});
      throw error;
    }
  }
}
module.exports={MeetingSummaries};

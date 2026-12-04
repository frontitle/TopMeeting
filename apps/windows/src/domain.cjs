const crypto = require('node:crypto');
const {transcriptTimeline}=require('./transcript-timeline.js');
function endpoint(base, suffix) {
  const url = new URL(base);
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) throw new Error('请输入不带凭据、查询参数的 HTTP(S) 服务地址');
  const path = url.pathname.replace(/\/+$/, '').replace(/\/(chat\/completions|audio\/transcriptions)$/, '');
  url.pathname = (path.endsWith('/v1') ? path : path+'/v1')+'/'+suffix;
  return url.href;
}
function separatedTranscript(meeting,{confirmedOnly=false}={}) {
  const evidence=[];
  for(const row of meeting.overlapPassages || []){
    const lines=[];
    if(row.participants?.length===2){
      const names=row.participants.map(person=>(meeting.speakers||[]).find(p=>p.id===person.id)?.name || person.name);
      const clock=s=>{
        const ticks=Math.round(s*100);
        return String(Math.floor(ticks/6000)).padStart(2,'0')+':'+((ticks%6000)/100).toFixed(2).padStart(5,'0');
      };
      lines.push('['+clock(row.start)+'–'+clock(row.end)+'] '+names.join(' + ')+' 同时发言');
    }
    for(const [index,track] of (row.tracks||[]).entries()){
      if(confirmedOnly && (track.excluded || !track.textConfirmed || !track.text))continue;
      const label=(meeting.speakers||[]).find(p=>p.id===track.speakerID)?.name || track.label || '声音 '+String.fromCharCode(65+index)+'（身份待确认）';
      const status=track.textConfirmed?'已核对':'待核对';
      lines.push(label+'（'+status+'）：'+(track.text || '文字待补'));
    }
    if(lines.length){
      const seconds=Math.floor(row.start);
      const stamp=Number.isFinite(seconds)?' ['+Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0')+']':'';
      evidence.push('重叠片段'+stamp+'\n'+lines.join('\n'));
    }
  }
  return evidence.join('\n\n');
}
function transcriptText(meeting){
  const rows=transcriptTimeline(meeting,{confirmedOnly:true});
  const out=[];
  for(const {line,passage} of rows){
    if(!line){
      if(passage.participants?.length===2)out.push(separatedTranscript({...meeting,overlapPassages:[{...passage,tracks:[]}]},{confirmedOnly:true}));
      continue;
    }
    if(!line.text?.trim())continue;
    const speakers=line.voices?.length?line.voices.map(v=>v.name).join('、'):line.speaker||'未标记';
    const seconds=Math.floor(line.start);
    const stamp=Number.isFinite(line.start) && seconds>=0?'['+Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0')+'] ':'';
    out.push(stamp+speakers+(line.recovery?'（同期分轨，已核对）':line.overlap?'（重叠发言）':'')+'：'+line.text);
  }
  return out.join('\n');
}
function summaryMaterial(meeting,format='timeline') {
  if(format==='timeline'){
    const content=transcriptText(meeting);
    if(!content.trim())throw new Error('请先转写录音或添加实录');
    return JSON.stringify({title:meeting.title,transcript:content,context:meeting.context||''});
  }
  const legacy=format==='legacy';
  const lines=legacy?meeting.lines:meeting.lines.filter(line=>line.text.trim());
  const original = lines.map(line=>{
    const speakers=line.voices?.length ? line.voices.map(voice=>voice.name).join('、') : line.speaker || '未标记';
    const seconds=Math.floor(line.start);
    const stamp=!legacy && Number.isFinite(line.start) && seconds>=0
      ? '['+Math.floor(seconds/60)+':'+String(seconds%60).padStart(2,'0')+'] ' : '';
    return `${stamp}${speakers}${line.overlap?'（重叠发言）':''}：${line.text}`;
  }).join('\n');
  const verified=separatedTranscript(meeting,{confirmedOnly:true});
  const hasPair=meeting.overlapPassages?.some(p=>p.participants?.length===2);
  const trackLabel=hasPair?'已确认的同时发言及分轨文字':legacy?'已人工核对的同期分轨（与原实录是同一时间的发言，请合并重复内容）':'同期录音中人工核对的分轨发言';
  const content=verified?[original,trackLabel,verified].filter(Boolean).join('\n'):original;
  if (!content.trim()) throw new Error('请先转写录音或添加实录');
  return JSON.stringify({title:meeting.title,transcript:content,context:meeting.context || ''});
}
function signatureOf(config,body){
  return crypto.createHash('sha256').update(JSON.stringify([config.base,body])).digest('hex');
}
function summaryInput(meeting, config,format='timeline') {
  const task=config.language==='en'?'Please prepare meeting notes in English using the following meeting material.':'请根据以下会议材料生成中文会议纪要。';
  const body = {model:config.model,stream:true,messages:[{role:'user',content:task+'\n'+summaryMaterial(meeting,format)}]};
  if (config.kind === 'openclaw') body.user = `topmeeting:${meeting.id}:notes`;
  const signature = 'v2:'+signatureOf(config,body);
  return {body,signature};
}
function hasCurrentSummary(meeting,config,signature) {
  if(!meeting.notes || !meeting.signature)return false;
  if(meeting.signature===signature)return true;
  if(meeting.signature.startsWith('v2:'))return meeting.signature===summaryInput(meeting,config,'prior').signature;
  if(!/^[a-f0-9]{64}$/.test(meeting.signature))return false;
  // Previous releases fingerprinted the entire request. Reconstruct it only to
  // recognize existing saved notes without triggering another provider call.
  const previous=config.language==='en'?'Write meeting notes in English with sections Summary, Topics, Decisions, Action items, Open questions. Distinguish suggestions from decisions. Never invent owners, deadlines or facts.':'请用中文生成结构化会议纪要，包含核心摘要、议题、明确决策、待办、待确认问题。区分建议与决定，不编造责任人、日期或事实。';
  const oldBody={model:config.model,stream:true,messages:[{role:'system',content:previous},{role:'user',content:summaryMaterial(meeting,'legacy')}]};
  if(config.kind==='openclaw')oldBody.user=`topmeeting:${meeting.id}:notes`;
  return meeting.signature===signatureOf(config,oldBody);
}
function assistantText(content){
  if(typeof content==='string')return content;
  if(!Array.isArray(content))return '';
  return content.filter(part=>part?.type==='text' && typeof part.text==='string').map(part=>part.text).join('');
}
function firstChoice(packet){
  if(packet?.error)throw new Error('模型服务返回错误');
  const choice=packet?.choices?.find(item=>item && (item.index===undefined || item.index===0));
  if(choice?.finish_reason && choice.finish_reason!=='stop')throw new Error('模型输出未完整结束，原纪要已保留');
  return choice;
}
async function readCompletion(response, delta) {
  if (!response.ok) throw new Error(`模型服务 HTTP ${response.status}`);
  const mime=(response.headers.get('content-type')||'').split(';')[0].trim().toLowerCase();
  if(mime==='application/json' || mime.endsWith('+json')){
    const text=assistantText(firstChoice(await response.json())?.message?.content);
    if(!text.trim())throw new Error('模型未返回纪要正文，原纪要已保留');
    delta(text);return text;
  }
  let pending='',result='',done=false; const decoder=new TextDecoder();
  const dataLines=[];
  function line(value) {
    if(value.startsWith('data:')){dataLines.push(value.slice(5).replace(/^ /,''));return;}
    if(value || !dataLines.length)return;
    const data=dataLines.join('\n').trim();dataLines.length=0;
    if(data==='[DONE]'){done=true;return;}
    if(!data)return;
    const text=assistantText(firstChoice(JSON.parse(data))?.delta?.content);
    if(text){result+=text;delta(text);}
  }
  for await (const chunk of response.body) {
    pending+=decoder.decode(chunk,{stream:true});
    let i; while(!done && (i=pending.indexOf('\n'))>=0){line(pending.slice(0,i).replace(/\r$/,''));pending=pending.slice(i+1);}
    if(done)break;
  }
  if(!done){pending+=decoder.decode();if(pending)line(pending.replace(/\r$/,''));line('');}
  if(!done || !result.trim()) throw new Error('模型输出未完整结束，原纪要已保留');
  return result;
}
module.exports={transcriptText,endpoint,summaryInput,hasCurrentSummary,readCompletion,separatedTranscript};

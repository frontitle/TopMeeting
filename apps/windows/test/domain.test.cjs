const {test}=require('node:test'),assert=require('node:assert/strict');const {endpoint,summaryInput,readCompletion}=require('../src/domain.cjs');
test('endpoint rejects embedded credentials and normalizes route',()=>{assert.equal(endpoint('http://localhost:18789/v1/chat/completions','chat/completions'),'http://localhost:18789/v1/chat/completions');assert.throws(()=>endpoint('https://user:secret@example.com','audio/transcriptions'));assert.throws(()=>endpoint('file:///tmp','chat/completions'));});
test('provider sessions and summary dedup reflect text/model changes, exclude tokens',()=>{const m={id:'fixture',title:'Test',lines:[{text:'Discuss, not decided',speaker:'A'}]},c={kind:'openclaw',base:'http://localhost',model:'test'};assert.equal(summaryInput(m,c).body.user,'topmeeting:fixture:notes');assert.equal(summaryInput(m,{...c,kind:'compatible'}).body.user,undefined);assert.equal(summaryInput(m,c).signature,summaryInput(m,{...c,token:'secret'}).signature);assert.notEqual(summaryInput(m,c).signature,summaryInput(m,{...c,model:'other'}).signature);});
test('SSE handles split UTF8 and refuses truncated output',async()=>{const text='data: '+JSON.stringify({choices:[{delta:{content:'会议'}}]})+'\n\ndata: [DONE]\n\n';const bytes=new TextEncoder().encode(text);const response=new Response(new ReadableStream({start(controller){for(let i=0;i<bytes.length;i+=3)controller.enqueue(bytes.slice(i,i+3));controller.close();}}));let result='';assert.equal(await readCompletion(response,x=>result+=x),'会议');assert.equal(result,'会议');await assert.rejects(()=>readCompletion(new Response(text.replace('data: [DONE]','data: ')),()=>{}));});

test('summary cache and outgoing context incorporate only verified split audio text',()=>{
 const config={model:'x',base:'http://localhost'}, meeting={id:'m',lines:[{text:'original'}]};
 const before=summaryInput(meeting,config).signature;
 meeting.overlapPassages=[{start:8,tracks:[{text:'unverified draft',speakerID:null},{text:'listen again',label:'Lin'}]}];
 assert.equal(summaryInput(meeting,config).signature,before);
 meeting.overlapPassages[0].tracks[1].textConfirmed=true;
 const result=summaryInput(meeting,config);
 assert.notEqual(result.signature,before);
 const prompt=result.body.messages[0].content;
 assert.ok(prompt.includes('listen again') && prompt.includes('Lin') && !prompt.includes('unverified draft'));
});

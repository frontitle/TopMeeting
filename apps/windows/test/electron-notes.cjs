// Run with Electron. Uses the production renderer, IPC, microphone recorder,
// filesystem and HTTP adapter in an isolated profile; the voice worker, agent
// answers and already configured provider are deterministic local fixtures.
const {app,BrowserWindow}=require('electron'), fs=require('node:fs'),path=require('node:path');
const {tmpdir}=require('node:os'),http=require('node:http'),assert=require('node:assert/strict');
const src=path.resolve(__dirname,'../src'),out=path.resolve(__dirname,'../../../reports/intelligent-notes-qa/windows');
const profile=fs.mkdtempSync(path.join(tmpdir(),'topmeeting-agent-qa-'));
const history=path.join(profile,'meetings.json'),id='synthetic-review';
app.setPath('userData',profile);app.setPath('sessionData',profile);
app.commandLine.appendSwitch('use-fake-device-for-media-stream');app.commandLine.appendSwitch('use-fake-ui-for-media-stream');
app.commandLine.appendSwitch('disable-background-networking');
fs.mkdirSync(out,{recursive:true});
fs.writeFileSync(history,JSON.stringify([{id,title:'设备验收周会',date:new Date().toISOString(),duration:40,
  lines:[{id:'lineA',speaker:'林悦',speakerID:'a',text:'先听一段样本。',start:12,end:15}],speakers:[{id:'a',name:'林悦'}],
  recordings:[],notes:'上一份已保存纪要。'}]));
const {LocalSpeech}=require(path.join(src,'local-speech.cjs'));
let speech,blocks=0;
LocalSpeech.prototype.check=async()=>true;
LocalSpeech.prototype.start=async function(){speech=this;this.child={kill(){}};};
LocalSpeech.prototype.command=async function(name){if(name==='audio')blocks++;if(name==='finish')this.child=null;return {};};
LocalSpeech.prototype.recover=async()=>({duration:2,passages:[]});
const submitted=[],final='## 如何验收\n\n| 项目 | 负责人 |\n| --- | --- |\n| 远处发言 | 林悦 |\n\n> 增补第二轮验收。[00:42]';
let firstResponse;
const server=http.createServer(async(req,res)=>{
  let bytes='';for await(const chunk of req)bytes+=chunk;
  submitted.push(JSON.parse(bytes));
  if(submitted.length===1){
    firstResponse=res;res.writeHead(200,{'Content-Type':'text/event-stream'});
    res.write('data: '+JSON.stringify({choices:[{delta:{content:'会中初稿。'}}]})+'\n\n');
  }else{
    res.writeHead(200,{'Content-Type':'application/json'});
    res.end(JSON.stringify({choices:[{message:{content:final}}]}));
  }
});
const wait=ms=>new Promise(r=>setTimeout(r,ms));
async function until(check,description){
  for(let i=0;i<210;i++){if(await check())return;await wait(80);}
  throw Error('Timed out waiting for '+description);
}
server.listen(0,'127.0.0.1',()=>{
  const {EncryptedSettings}=require(path.join(src,'encrypted-settings.cjs'));
  const load=EncryptedSettings.prototype.load;
  EncryptedSettings.prototype.load=async function(){
    if(path.basename(this.file)==='credentials.bin')return {kind:'compatible',model:'example',base:'http://127.0.0.1:'+server.address().port};
    return load.call(this);
  };
  require(path.join(src,'main.cjs'));
  app.whenReady().then(async()=>{
    let win;
    await until(()=>{win=BrowserWindow.getAllWindows().find(w=>w.webContents.getURL().endsWith('/index.html'));return win;},'real workspace');
    const ui=code=>win.webContents.executeJavaScript(code);
    await until(()=>ui("document.querySelector('#title')?.value==='设备验收周会'"),'meeting');
    win.setContentSize(1190,740);
    await ui("document.getElementById('record').click()");
    await until(()=>blocks>=2,'microphone PCM through native IPC');
    assert.equal(await ui("document.getElementById('summarize').getAttribute('aria-disabled')"),'false');
    await ui("document.getElementById('summarize').click()");
    await until(()=>ui("document.getElementById('notesStatus').textContent==='生成中'"),'real provider text');
    assert.equal(await ui("document.getElementById('notes').textContent"),'上一份已保存纪要。');
    assert.equal(await ui('recorder.state'),'recording');
    fs.writeFileSync(path.join(out,'electron-live.png'),(await win.webContents.capturePage()).toPNG());
    speech.onEvent({type:'final',text:'补充第二轮验收。',speaker:'林悦',speakerID:'a',start:42,end:44});
    await until(()=>ui("document.querySelectorAll('.line').length===2"),'committed second paragraph');
    await ui("document.getElementById('record').click()");
    await until(()=>ui('recorder===null'),'recording finished');
    assert.equal(submitted.length,1,'Final request must wait for the active live response');
    firstResponse.end('data: [DONE]\n\n');
    await until(()=>ui("document.querySelector('#notes table td')?.textContent==='远处发言'"),'saved final document');
    assert.equal(submitted.length,2);
    assert.ok(!JSON.stringify(submitted[0]).includes('补充第二轮验收'));
    assert.ok(JSON.stringify(submitted[1]).includes('补充第二轮验收'));
    const stored=JSON.parse(fs.readFileSync(history))[0];
    assert.equal(stored.notes,final);assert.equal(stored.lines.length,2);
    await ui("requestNotes()");assert.equal(submitted.length,2,'Unchanged final input consumed another request');
    // Dismiss the optional document account suggestion for the document QA image.
    await ui("if(!document.getElementById('docHint').hidden)document.getElementById('hideDocHint').click()");
    fs.writeFileSync(path.join(out,'electron-final.png'),(await win.webContents.capturePage()).toPNG());
    const receipt={host:process.platform,electron:process.versions.electron,agent:'synthetic loopback HTTP / SSE and JSON',
      voice:'synthetic microphone and worker results',pcmBlocks:blocks,requests:submitted.length,finalParagraphs:stored.lines.length,finalOnDisk:stored.notes===final};
    fs.writeFileSync(path.join(out,'electron.json'),JSON.stringify(receipt,null,2));
    console.log('PASS',receipt);server.close();app.exit(0);
  }).catch(error=>{console.error(error);server.close();app.exit(1);});
});

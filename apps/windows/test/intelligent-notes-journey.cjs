const {chromium}=require('playwright-core');
const {mkdirSync}=require('node:fs');
const {pathToFileURL}=require('node:url');
const path=require('node:path'),assert=require('node:assert/strict');

(async()=>{
  const root=path.resolve(__dirname,'../../..'),out=path.join(root,'reports/intelligent-notes-qa/windows');
  mkdirSync(out,{recursive:true});
  const browser=await chromium.launch({channel:'chrome',headless:true});
  try{
    const page=await browser.newPage({viewport:{width:1190,height:740},colorScheme:'light'});
    const remote=[],errors=[];
    page.on('request',r=>{if(/^https?:/.test(r.url()))remote.push(r.url());});
    page.on('pageerror',error=>errors.push(error.message));
    await page.addInitScript(()=>{
      const m={
        id:'review',title:'设备验收周会',date:'2026-11-20',speakers:[{id:'lin',name:'林悦'}],duration:300,recordings:[],
        lines:[
          {id:'lineA',speaker:'林悦',speakerID:'lin',start:12,end:18,text:'我们先听一段真实录音，再确认两轮验收的范围。'},
          {id:'lineB',speaker:'顾言',start:68,end:79,text:'第一轮测远处发言，第二轮查重叠发言。周五我来同步结果。'}
        ],documents:{feishu:{url:'https://docs.example.invalid/sample'}},
        notes:[
          '## 两轮验收怎么安排', '',
          '先回听会议室原音，再核对 **远处发言** 和 **两人抢话**。[00:12]', '',
          '| 轮次 | 验收内容 | 负责人 |','| --- | --- | --- |','| 第一轮 | 远处发言 | 林悦 |','| 第二轮 | 重叠发言 | 顾言 |','',
          '> 周五同步结果，再讨论下一轮范围。[01:08]','',
          '### 记录格式','```text','场次 = 房间 / 日期','状态 = 待回听','```','',
          '- [x] 确定样本','- [ ] 回听后填写 [验收记录](https://docs.example.invalid/review)'
        ].join('\n')
      };
      const other={...m,id:'other',title:'上次评审',notes:'另一场只有这段普通文字。',documents:{}};
      const db={meetings:[m,other],config:{},accounts:[{id:'feishu',name:'飞书文档'}],summaries:{}};
      window.fixture={m,other,db,seq:0,events:[]};
      window.phase=(id,run,phase,extra={})=>{
        const previous=db.summaries[id];
        db.summaries[id]={runID:run,phase,...(phase==='receiving'?{text:(previous?.text||'')+extra.delta}:{}),...(phase==='failed'?{message:extra.message}:{})};
        window.onAgent({id,runID:run,phase,...extra});
      };
      window.api=new Proxy({
        load:async()=>structuredClone(db),updateStatus:async()=>({phase:'idle',version:'test',action:'check'}),
        onDelta:fn=>window.onAgent=fn,onUpdate:fn=>window.onMeeting=fn,
        openDocument:async(id,provider)=>{fixture.opened=[id,provider];},
        summarize:id=>new Promise((resolve,reject)=>{
          const run='run'+(++fixture.seq);
          fixture.events.push({id,run});fixture.resolve=resolve;fixture.reject=reject;
          phase(id,run,'requesting');
        })
      },{get(target,name){return target[name]||(()=>{});}});
    });
    await page.goto(pathToFileURL(path.join(root,'apps/windows/src/index.html')).href);
    const notes=page.locator('#notes'),control=page.locator('#summarize');
    await page.waitForSelector('#notes table');
    assert.equal(await page.locator('#notesTitle').textContent(),'智能纪要');
    assert.equal(await page.locator('#notesStatus').textContent(),'未连接模型');
    assert.equal(await notes.locator('thead th').count(),3);
    assert.equal(await notes.locator('tbody td').count(),6);
    assert.equal(await notes.locator('pre code').textContent(),'场次 = 房间 / 日期\n状态 = 待回听');
    assert.equal(await notes.locator('strong').count(),2);
    await notes.locator('.source-time').first().click();
    assert.ok(await page.locator('[data-line-id=lineA]:focus').count());
    await page.locator('#doclinks button').click();
    assert.deepEqual(await page.evaluate(()=>fixture.opened),['review','feishu']);
    await page.click('#notesTitle');
    await notes.getByRole('button',{name:'验收记录'}).click();
    assert.ok(await notes.locator('.note-address').isVisible());
    assert.ok((await notes.locator('.note-address').textContent()).includes('https://'));
    await notes.getByRole('button',{name:'验收记录'}).click();
    await control.click();await page.waitForSelector('#dialog[open]');await page.locator('#close').click();
    await page.evaluate(async()=>{fixture.db.config={base:'http://localhost',model:'local/agent'};await reload();});
    assert.equal(await page.locator('#notesStatus').textContent(),'连接未验证');
    assert.equal(await page.locator('#notice').textContent(),'');
    await page.screenshot({path:path.join(out,'document.png')});
    const first=await notes.innerText();
    await control.click();await page.waitForFunction(()=>$('notesStatus').textContent==='连接中');
    await page.evaluate(()=>phase('review','run1','receiving',{delta:'临时文本',length:4}));
    await page.waitForFunction(()=>$('notesStatus').textContent==='生成中');
    assert.equal(await notes.innerText(),first);
    await page.emulateMedia({reducedMotion:'reduce'});
    assert.equal(await page.locator('.agent-mark').evaluate(n=>getComputedStyle(n,'::after').animationName),'none');
    await page.screenshot({path:path.join(out,'updating.png')});
    await page.evaluate(()=>{
      phase('review','run1','failed',{message:'连接中断。'});
      fixture.reject(Error('连接中断。'));
    });
    await page.waitForSelector('#notesError:visible');assert.equal(await notes.innerText(),first);
    await page.screenshot({path:path.join(out,'failed.png')});
    await control.click();await page.waitForFunction(()=>fixture.seq===2);
    await page.evaluate(()=>{
      window.onAgent({id:'review',runID:'run1',phase:'receiving',delta:'过期回复',length:4});
      fixture.m.notes='只保留服务本次返回的普通文字。\n第二行没有标题。';
      phase('review','run2','saved');fixture.resolve();
    });
    await page.waitForFunction(()=>$('notes').textContent.includes('第二行没有标题。'));
    assert.equal(await notes.locator('h3,h4,table').count(),0);
    await page.evaluate(async()=>{
      fixture.m.notes='';delete fixture.db.summaries.review;await reload();
    });
    await control.click();await page.waitForFunction(()=>fixture.seq===3);
    await page.evaluate(()=>phase('review','run3','receiving',{delta:'首段原文。',length:5}));
    await page.waitForFunction(()=>$('notes').textContent==='首段原文。');
    await page.evaluate(async()=>{
      await reload();
      onAgent({id:'review',runID:'run3',phase:'receiving',delta:'首段原文。',length:5});
      phase('review','run3','receiving',{delta:'第二句。',length:9});
    });
    await page.waitForFunction(()=>$('notes').textContent==='首段原文。第二句。');
    await page.evaluate(()=>{
      fixture.originalParagraph=$('notes').querySelector('p');
      phase('review','run3','receiving',{delta:'\n\n## 本轮范围\n\n以原音为准。'});
    });
    await page.waitForSelector('#notes h4');
    assert.equal(await page.locator('#notes h4').textContent(),'本轮范围');
    assert.ok(await page.evaluate(()=>fixture.originalParagraph===$('notes').querySelector('p')));
    await page.locator('.meeting-row').filter({hasText:'上次评审'}).click();
    await page.waitForFunction(()=>$('notes').textContent.includes('另一场'));
    await page.evaluate(()=>{phase('review','run3','failed',{message:'连接中断。'});fixture.reject(Error('连接中断。'));});
    assert.equal(await notes.textContent(),'另一场只有这段普通文字。');
    await page.locator('.meeting-row').filter({hasText:'设备验收周会'}).click();
    assert.equal(await notes.textContent(),'首段原文。第二句。本轮范围以原音为准。');
    assert.ok((await page.locator('#notesError').textContent()).includes('尚未保存'));
    await page.evaluate(async()=>{
      fixture.m.notes='测试输出\n\n<img data-test src="https://assets.example.invalid/img.png">\n\n![示图](https://assets.example.invalid/plot.png)\n\n`[00:12]`\n\n| A | B |\n|---|---|\n| a | b | 额外单元格 |';
      delete fixture.db.summaries.review;await reload();
    });
    assert.equal(await notes.locator('img,script,iframe,object,a').count(),0);
    assert.ok((await notes.textContent()).includes('<img data-test'));
    assert.ok((await notes.textContent()).includes('额外单元格'));
    assert.equal(await notes.locator('code .source-time').count(),0);
    await notes.getByRole('button',{name:'示图'}).click();
    assert.ok((await notes.innerText()).includes('https://assets.example.invalid/plot.png'));
    await page.emulateMedia({colorScheme:'dark',reducedMotion:'no-preference'});
    await page.setViewportSize({width:740,height:680});
    await page.locator('.workspace-switch [data-pane=notes]').click();
    assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);
    assert.deepEqual(remote,[]);assert.deepEqual(errors,[]);
    console.log('PASS: freeform agent document, local GFM, safe citations and references, request truth, interruption, stream isolation, retry, reduced motion and narrow layout.');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});

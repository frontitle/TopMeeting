// The agent owns the document's structure. Only local DOM elements are
// constructed; provider HTML, images and URLs never become active content.
window.noteMarkdown = (() => {
  const node = (tag, text) => {
    const result = document.createElement(tag);
    if (text !== undefined) result.textContent = text;
    return result;
  };
  const simple = { paragraph:'p', strong:'strong', em:'em', del:'del', blockquote:'blockquote', list_item:'li' };

  function appendText(parent, text) {
    const pattern = /\[(\d{1,3}:[0-5]\d(?::[0-5]\d)?)(?:\s*[–—-]\s*\d{1,3}:[0-5]\d(?::[0-5]\d)?)?\]/g;
    let cursor = 0;
    for (const hit of text.matchAll(pattern)) {
      parent.append(text.slice(cursor, hit.index));
      const source = node('span', hit[0]);
      source.dataset.sourceSeconds = hit[1].split(':').reduce((total,n)=>total*60+Number(n),0);
      source.dataset.sourceLabel = hit[0];
      parent.append(source);
      cursor = hit.index + hit[0].length;
    }
    parent.append(text.slice(cursor));
  }

  function tableFor(token) {
    // GFM discards surplus cells. Keep malformed tables as literal text
    // when formatting would silently discard part of the agent's answer.
    const extra=token.raw.trimEnd().split('\n').slice(2).some(row=>
      row.trim().replace(/^\||(?<!\\)\|$/g,'').split(/(?<!\\)\|/).length>token.header.length);
    if(extra)return node('p',token.raw);
    const wrapper=node('div'), table=node('table'), head=node('thead'), body=node('tbody');
    wrapper.className='notes-table';
    table.style.minWidth=token.header.length*88+'px';
    for(const [index,cells] of [token.header,...token.rows].entries()){
      const row=node('tr');
      for(const cell of cells){
        const entry=node(index===0?'th':'td');
        if(index===0)entry.scope='col';
        if(cell.align)entry.dataset.align=cell.align;
        appendTokens(entry,cell.tokens);
        row.append(entry);
      }
      (index===0?head:body).append(row);
    }
    table.append(head,body);wrapper.append(table);
    return wrapper;
  }
  function reference(token){
    const wrapper=node('span');wrapper.className='note-reference';
    const label=token.text || (token.type==='image'?'图片':token.href);
    if(token.autolink || label===token.href){wrapper.textContent=label;return wrapper;}
    const toggle=node('button'),url=node('span','（'+token.href+'）');
    toggle.type='button';toggle.title='显示引用地址';toggle.setAttribute('aria-expanded','false');
    // A link can contain emphasis or an image. Flatten to a readable label so
    // that nested provider references cannot produce nested interactive nodes.
    function plain(items){return items.map(t=>t.tokens?.length?plain(t.tokens):t.text??t.raw).join('');}
    toggle.textContent=token.tokens?.length?plain(token.tokens):label;
    if(!toggle.textContent)toggle.textContent=label;
    url.className='note-address';url.hidden=true;
    toggle.onclick=()=>{
      url.hidden=!url.hidden;toggle.setAttribute('aria-expanded',String(!url.hidden));
      toggle.title=url.hidden?'显示引用地址':'收起引用地址';
    };
    wrapper.append(toggle,url);return wrapper;
  }
  function appendTokens(parent,tokens) {
    for (const t of tokens) {
      let child;
      if(Object.hasOwn(simple,t.type))child=node(simple[t.type]);
      else switch(t.type){
        case 'space': continue;
        case 'heading': child=node('h'+Math.min(6,t.depth+2)); break;
        case 'list':
          child=node(t.ordered?'ol':'ul');
          if(t.ordered && Number.isInteger(t.start))child.start=t.start;
          appendTokens(child,t.items);parent.append(child);continue;
        case 'table': parent.append(tableFor(t));continue;
        case 'link':case 'image':parent.append(reference(t));continue;
        case 'code':
          child=node('pre');
          if(t.lang){
            const language=node('span',t.lang.split(/\s/u)[0]);
            language.className='code-language';child.append(language);
          }
          child.append(node('code',t.text));
          parent.append(child);continue;
        case 'codespan':parent.append(node('code',t.text));continue;
        case 'checkbox':
          child=node('span',t.checked?'☑ ':'☐ ');
          child.className='notes-check';child.setAttribute('role','img');
          child.setAttribute('aria-label',t.checked?'已完成':'未完成');
          parent.append(child);continue;
        case 'br':case 'hr':parent.append(node(t.type));continue;
        case 'escape':parent.append(t.text);continue;
        case 'text':
          if(t.tokens)appendTokens(parent,t.tokens);
          else appendText(parent,t.text);
          continue;
        default:
          // Keeping the original literal also preserves destinations, detached
          // reference definitions, and syntax the client does not interpret.
          parent.append(document.createTextNode(t.raw));continue;
      }
      appendTokens(child,t.tokens||[]);parent.append(child);
    }
  }
  function documentFor(text){
    const fragment=document.createDocumentFragment();
    try{appendTokens(fragment,marked.lexer(text,{gfm:true}));}
    catch{return node('div',text);}
    return fragment;
  }
  function updateSources(article,meeting){
    // Retain selected text and focus when later recognition events only change
    // the transcript. An unmatched time stays visible as the agent wrote it.
    const sources=article.querySelectorAll('[data-source-seconds]');
    if(!sources.length)return;
    const lines=transcriptTimeline(meeting).flatMap(entry=>entry.line?[entry.line]:[]);
    for(const source of sources){
      const seconds=Number(source.dataset.sourceSeconds);
      const line=lines.find(l=>Number.isFinite(l.start) && Number.isFinite(l.end) && l.start<=seconds && seconds<=l.end)
        ||lines.find(l=>Math.abs(l.start-seconds)<1);
      if(source.dataset.lineId===(line?.id||undefined))continue;
      const label=source.dataset.sourceLabel, next=node(line?'button':'span',line?label.slice(1,-1):label);
      next.dataset.sourceSeconds=String(seconds);next.dataset.sourceLabel=label;
      if(line){
        next.dataset.lineId=line.id;next.type='button';next.className='source-time';
        next.title='定位到这段实录';next.setAttribute('aria-label',next.title+' '+next.textContent);
        const glyph=node('i');glyph.className='icon link';glyph.setAttribute('aria-hidden','true');next.prepend(glyph);
        next.onclick=()=>action(()=>transcriptFollow.reveal(line.id));
      }
      source.replaceWith(next);
    }
  }
  return {documentFor,updateSources};
})();

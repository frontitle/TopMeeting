const {test}=require('node:test');
const assert=require('node:assert/strict');
const {EventEmitter}=require('node:events');
const {PassThrough}=require('node:stream');
const {LocalSpeech}=require('../src/local-speech.cjs');

test('a finished worker exiting late cannot reject requests in a resumed capture',async()=>{
  const children=[],speech=new LocalSpeech('.','.',()=>{});
  speech.launch=()=>{
    const child=new EventEmitter();
    child.stdin=new PassThrough();child.stdout=new PassThrough();children.push(child);
    setImmediate(()=>child.stdout.write('{"type":"ready"}\n'));
    return child;
  };
  await speech.start({id:'same',duration:0});
  const first=children[0],finish=speech.command('finish',{},'finished');
  first.stdout.write('{"type":"finished"}\n');
  await finish;
  await speech.start({id:'same',duration:4});
  const second=children[1],ack=speech.command('test',{},'ack');
  first.emit('close',0);
  second.stdout.write('{"type":"ack"}\n');
  assert.equal((await ack).type,'ack');
  assert.equal(speech.child,second);
  second.emit('close',0);
});

'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const cp = require('node:child_process');
const { Lan, Mac, Tap, isPin, privateIP } = require('../../.build/harmony/core/Discovery');
const { Session, Frame, Packets, signal, allowedText, readControl } = require('../../.build/harmony/core/Protocol');
const { Point, Fit, Touch } = require('../../.build/harmony/core/Touch');
const x509 = require('../../.build/harmony/core/Certificate');
const uuid = () => crypto.randomUUID().toUpperCase();
const macPin = 'A'.repeat(64), phonePin = 'B'.repeat(64);
const now = 1798454400123;
const local = new Lan('192.168.42.103', 24, 6);
const offer = {v:'1', kind:'m', id:uuid(), addr:'192.168.42.100', pk:macPin};
const mac = new Mac(offer, local);
const tap = new Tap(mac, local, phonePin, uuid(), now);
const response = {...offer, kind:'r', port:'53555', until:String(tap.deadline), x:'leaf1',
  ticket:tap.ticket, c0:'a'.repeat(220), c1:'d'.repeat(220), c2:'e'.repeat(116)};
const sampleId = uuid();
const sampleDisplay = {id:sampleId,width:1440,height:900,builtIn:true,main:true};
const size = {width:1280, height:800, rate:60};
const view = {viewing:{_0:size, demo:true, keyboard:true, rightClick:true}};
const received = value => Buffer.from(JSON.stringify(value));
const grant = () => ({permission:{_0:uuid()}});
function rawFrame(seq=0, key=true) {
  const bytes = Buffer.from([0,0,0,0, 0,2,0,2, 0x67,0x42,0x68,0x91, 0,0,0,2, 6,3, 0,0,0,3, key?0x65:0x41,4,1]);
  bytes.writeUInt32BE(seq);
  return new Uint8Array(bytes);
}
function setup() {
  const sent=[], events=[];
  const session=new Session({
    send:bytes => {
      assert.equal(bytes[0],1);
      assert.equal(new DataView(bytes.buffer).getUint32(1), bytes.length-5);
      sent.push(JSON.parse(readControl(bytes.slice(5))));
    },
    displays:() => events.push('displays'), viewing:() => events.push('viewing'), first:() => events.push('first'),
    permission:b => events.push(b?'grant':'revoke'), video:f => events.push('frame'+f.number),
    ended:b => events.push(b?'declined':'ended')
  });
  session.start();
  assert.deepEqual(sent.shift(),{request:{}});
  return {session, sent, events, host:o=>session.receive(1,received(o))};
}
function live(format=view) {
  const h=setup();
  h.host(format);
  h.session.receive(2,rawFrame());
  h.session.rendered(0);
  h.host(grant());
  assert.equal(h.sent.shift().displayed._0,0);
  return {...h, lease:h.session.lease(), touch:new Touch(h.session)};
}
const actions = sent => sent.map(s => Object.keys(s.pointer._1)[0]);

test('restrict Wi-Fi to usable same-subnet private IPv4', () => {
  for (const ip of ['0.0.0.0','1.1.1.1','127.0.0.1','::1','10.1.1.256','10.0.00.1','172.32.0.1','172.15.0.2',
    '192.168.42.103','192.168.43.4','192.168.42.0','192.168.42.255','example.org']) assert.throws(()=>local.check(ip));
  for (const ip of ['10.1.254.1','172.16.1.2','172.31.255.255','192.168.1.1']) assert.equal(privateIP(ip).length,4);
  for (const prefix of [7,31,32,25.5]) assert.throws(()=>new Lan('10.0.2.4',prefix,5));
  assert(!local.matches(new Lan(local.address,24,7)));
  assert(!local.matches(new Lan(local.address,25,6)));
  assert(local.matches(new Lan(local.address,24,6)));
});
test('offer has no port or trust, request is single-tap and short lived',()=>{
  assert(!isPin('A'.repeat(12)));
  for (const edit of [{v:'2'},{kind:'r'},{extra:'x'},{port:'81'},{id:'x'},{pk:'A'.repeat(63)},{addr:'192.168.44.1'}])
    assert.throws(()=>new Mac({...offer,...edit},local));
  assert.throws(()=>new Tap(mac,local,macPin,uuid(),now));
  assert.deepEqual(tap.request(),{v:'1',kind:'p',id:offer.id,pk:phonePin,ticket:tap.ticket,addr:local.address,
    until:String(Math.floor(now/1000)+90),x:'leaf1'});
  assert.equal(tap.match(response,now).certificate.length,556);
  assert.throws(()=>new Tap(mac,local,phonePin,uuid(),now).match(response,now));
});
test('reject replay, wrong identity, missing leaf, extension injection and invalid endpoints',()=>{
  assert.throws(()=>tap.match(response,now+90000));
  for (const edit of [{id:uuid()},{ticket:uuid()},{pk:phonePin},{addr:'192.168.42.99'},{v:'2'},{kind:'m'},
    {port:'1023'},{port:'65536'},{port:'01024'},{x:'v2'},{until:String(tap.deadline+1)},{c0:''},{c2:'@@@='},
    {bad:'anything'},{c1:'a'.repeat(219)},{c2:'abc'}]) assert.throws(()=>tap.match({...response,...edit},now));
});
test('every split of the 5-byte header, payload and coalesced messages',()=>{
  const a=signal('{"ping":{}}'), b=signal('{"pong":{}}');
  const bytes=Buffer.concat([a,b]);
  for(let i=0;i<=bytes.length;i++){
    const parser=new Packets(), out=[];
    const consume=(k,p)=>{assert.equal(k,1);out.push(readControl(p));};
    parser.feed(bytes.subarray(0,i),consume);
    parser.feed(bytes.subarray(i),consume);
    assert.deepEqual(out,['{"ping":{}}','{"pong":{}}']);
  }
});
test('reject unknown tags and excessive lengths before payload allocation',()=>{
  for(const header of [[1,0,0,0,0],[3,0,0,0,1],[1,0,0,8,1],[2,0,64,0,1],[2,255,255,255,255]])
    assert.throws(()=>new Packets().feed(new Uint8Array(header),()=>{}));
  assert.throws(()=>signal('x'.repeat(2049)));
  assert.throws(()=>readControl(new Uint8Array([0xff])));
});
test('one-use display menu, no bypass, valid UTF-8 JSON and legacy 30 fps',()=>{
  const {host,session,sent}=setup();
  host({ping:{}});
  host({pong:{}});
  host({displayOptions:{_0:[sampleDisplay]}});
  assert(!session.select(uuid()));
  assert.throws(()=>host(view));
  assert(session.select(sampleId));
  assert(!session.select(sampleId));
  assert.throws(()=>host({displayOptions:{_0:[sampleDisplay]}}));
  host({viewing:{_0:{width:1280,height:800},demo:false}});
  assert.equal(session.format.rate,30);
  assert.deepEqual(sent,[{pong:{}},{selectDisplay:{_0:sampleId}}]);
});
test('reject duplicate, missing and ambiguous displays',()=>{
  for (const list of [[],[sampleDisplay,sampleDisplay],[sampleDisplay,{...sampleDisplay,id:uuid()}],
    [{...sampleDisplay,width:127}],[{...sampleDisplay,main:1}],[{...sampleDisplay,id:'1'}],
    Array.from({length:13},()=>({...sampleDisplay,id:uuid(),main:false}))])
    assert.throws(()=>setup().host({displayOptions:{_0:list}}));
});
test('reject unknown messages, out-of-order permissions and invalid video formats',()=>{
  for(const m of [{permission:{}},grant(),{end:{bad:1}},{ping:{},pong:{}},{keyboard:{}},{viewing:{_0:size}},
    {viewing:{_0:size,demo:true,keyboard:'yes'}},{ping:[]},null,{}]) assert.throws(()=>setup().host(m));
  for(const edit of [{width:127},{width:1921},{width:501},{height:'1000'},{height:1900},{rate:120},{rate:0}])
    assert.throws(()=>setup().host({viewing:{_0:{...size,...edit},demo:true}}));
});
test('Annex B conversion preserves all units, refuses invalid headers',()=>{
  const f=new Frame(rawFrame());
  assert.deepEqual([...f.config],[0,0,0,1,103,66,0,0,0,1,104,145]);
  assert.deepEqual([...f.bytes],[0,0,0,1,6,3,0,0,0,1,101,4,1]);
  for(const [i,n] of [[4,17],[5,0],[7,0],[8,6],[10,7],[15,0],[15,70],[16,0xff],[21,4],[22,0x67],[22,9]]){
    const data=rawFrame(); data[i]=n;
    assert.throws(()=>new Frame(data));
  }
  const bytes=rawFrame();
  for(let i=0;i<bytes.length;i++) assert.throws(()=>new Frame(bytes.slice(0,i)));
});
test('bound decoder backlog, stable SPS/PPS, sequence and ACK order',()=>{
  const {session,host}=setup();
  assert.throws(()=>session.receive(2,rawFrame()));
  host(view);
  assert.throws(()=>session.receive(2,rawFrame(1)));
  assert.throws(()=>session.receive(2,rawFrame(0,false)));
  session.receive(2,rawFrame());
  const changed=rawFrame(1); changed[9] ^= 1;
  assert.throws(()=>session.receive(2,changed));
  for(let i=1;i<4;i++)session.receive(2,rawFrame(i,false));
  assert.throws(()=>session.receive(2,rawFrame(4,false)));
  assert.throws(()=>session.rendered(1));
  session.rendered(0);
  assert.throws(()=>session.rendered(0));
  session.receive(2,rawFrame(4));
});
test('no ACK or control until first rendered frame and explicit grant',()=>{
  const {session,host,sent,events}=setup();
  host(view);session.receive(2,rawFrame());
  assert.deepEqual(sent,[]);
  assert.throws(()=>host(grant()));
  assert(!session.pointer(-1,'down',0,0));
  session.rendered(0);
  assert(!session.key(-1,'enter'));
  assert(!session.pointer(-1,'down',100,100));
  host(grant());
  assert(session.pointer(session.lease(),'hover',10,10));
  assert.deepEqual(events,['viewing','frame0','first','grant']);
  assert.equal(sent[0].displayed._0,0);
});
test('revoke drops pending gestures and IME callbacks even if granted again',()=>{
  const {session,host,lease,touch,sent}=live();
  touch.resize(400,720);
  touch.down([new Point(200,360)],1);touch.move([new Point(220,360)]);
  host({permission:{}});
  touch.cancel();
  host(grant());
  assert(!session.key(lease,'text','old'));
  assert(!session.pointer(lease,'up'));
  assert(session.key(session.lease(),'text','new'));
  assert.deepEqual(actions(sent.slice(0,2)),['down','drag']);
  assert.equal(sent[2].keyboard._1.text._0,'new');
  session.close();
  assert(!session.pointer(session.lease(),'down',2,2));
});
test('refusal and end invalidate pending selections',()=>{
  const {host,session,events}=setup();
  host({displayOptions:{_0:[sampleDisplay]}});
  host({declined:{}});
  assert(!session.select(sampleId));
  assert.throws(()=>session.start());
  assert.deepEqual(events,['displays','declined']);
  const watch=live();
  watch.host({end:{}});
  assert(!watch.session.key(watch.lease,'enter'));
});
test('reject unsupported commands, invalid key commits, stale token and out of bounds coordinates',()=>{
  const {session,lease,sent}=live();
  for(const [cmd,x,y] of [['drag',1,1],['up',0,0],['wheel',0,0],['wheel',361,0],['wheel',-361,0],
    ['down',-1,0],['down',0,800],['hover',1280,1],['hover',NaN,0],['shortcut',2,1]]) assert(!session.pointer(lease,cmd,x,y));
  for(const s of ['','a\n','\u009f','\u2028','\u2029','\ud800','\udc00','🙂'.repeat(11)]) assert(!allowedText(s));
  assert(session.key(lease,'text','今日见 😊'));
  assert.equal(sent[0].keyboard._1.text._0,'今日见 😊');
  assert(!session.key(lease,'paste','foo'));
  assert(session.pointer(lease,'down',0,799));
  assert(!session.key(lease,'enter'));
  assert(!session.pointer(lease,'wheel',1));
  assert(!session.pointer(lease,'rightClick'));
  assert(session.pointer(lease,'up'));
  const old=live({viewing:{_0:size,demo:true}});
  assert(!old.session.pointer(old.lease,'rightClick'));
  assert(!old.session.key(old.lease,'backspace'));
});
test('slab phone portrait, landscape, narrow and IME-resized viewports fit without cropping',()=>{
  for(const [w,h] of [[320,620],[360,724],[393,760],[412,861],[666,318],[770,342],[850,354],[350,255],[745,109],[289,492]]){
    for(const [sw,sh] of [[1280,800],[1920,1080],[900,1600]]){
      const fit=new Fit(w,h,sw,sh);
      assert(fit.left>=-1e-7 && fit.top>=-1e-7);
      assert(fit.width<=w+1e-7 && fit.height<=h+1e-7);
      assert(Math.abs(fit.width/fit.height-sw/sh)<1e-8);
      assert.deepEqual(fit.map(new Point(w/2,h/2)),new Point(sw/2,sh/2));
      assert.deepEqual(fit.map(new Point(fit.left,fit.top)),new Point(0,0));
      assert.deepEqual(fit.map(new Point(fit.left+fit.width-1e-6,fit.top+fit.height-1e-6)),new Point(sw-1,sh-1));
      if(fit.left>1)assert.equal(fit.map(new Point(0,h/2)),undefined);
      if(fit.top>1)assert.equal(fit.map(new Point(w/2,0)),undefined);
    }
  }
});
test('portrait drag to landscape and IME resize releases once, blocks old moves, next touch remaps',()=>{
  const {touch,sent}=live();
  touch.resize(360,760);
  touch.down([new Point(180,380)],1);touch.move([new Point(200,380)]);
  touch.resize(740,310);touch.resize(740,120);
  touch.move([new Point(355,50)]);touch.up(420);touch.cancel();
  assert.deepEqual(actions(sent),['down','drag','up']);
  touch.down([new Point(370,60)],500);touch.up(550);
  assert.deepEqual(actions(sent),['down','drag','up','down','up']);
  assert.deepEqual(sent[3].pointer._1.down,{_0:640,_1:400});
  touch.resize(360,760);touch.resize(740,310);
  touch.down([new Point(0,200)],600);touch.up(610);
  assert.equal(sent.length,5);
});
test('two-finger scroll never clicks, tap moves before right click, cancel never clicks',()=>{
  const {touch,sent}=live();
  const a=new Point(130,330),b=new Point(180,330);
  touch.resize(360,720);
  touch.down([a],100);touch.down([a,b],110);
  touch.move([new Point(130,344),new Point(180,344)]);touch.up(130);touch.up(141);
  touch.down([a],155);touch.down([a,b],175);touch.up(180);touch.up(190);
  touch.down([a],200);touch.cancel();touch.up(210);
  assert.deepEqual(actions(sent),['wheel','hover','rightClick']);
});
test('Swift rotating certificate fixture and trusted X.509 checks on current Mac',()=>{
  const profile=cp.execFileSync('.build/harmony/loopback',['--profile'],{encoding:'utf8'}).trim().split('\n');
  assert.deepEqual(JSON.parse(profile[1]),{permission:{}});
  const der=Buffer.from(profile[0],'base64');
  const leaf=new crypto.X509Certificate(der);
  const spki=leaf.publicKey.export({type:'spki',format:'der'});
  const ip='192.168.52.10';
  x509.checkProfile(der,spki,ip,Date.now());
  assert.throws(()=>x509.checkProfile(der,spki,ip,Date.now()+7300000));
  assert.throws(()=>x509.checkProfile(der,spki,ip,Date.now()-180000));
  const bad=Buffer.from(der);bad[bad.indexOf(Buffer.from('mac.neardesk.invalid'))]^=2;
  assert.throws(()=>x509.checkProfile(bad,spki,ip,Date.now()));
  assert.throws(()=>x509.checkProfile(der,spki,'',Date.now()));
  assert.throws(()=>x509.publicPoint(spki.subarray(1)));
});

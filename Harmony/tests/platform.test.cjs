'use strict';
// Run the same non-UI .ets files the HAP contains, substituting only the system
// boundaries. No target SDK is executed by Node. Never opens a socket.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const cp = require('node:child_process');
const crypto = require('node:crypto');
const { EventEmitter } = require('node:events');
const { signal } = require('../../.build/harmony/core/Protocol');
const { Point } = require('../../.build/harmony/core/Touch');
const { publicPoint } = require('../../.build/harmony/core/Certificate');
const studio = process.env.DEVECO_HOME || '/Applications/DevEco-Studio.app/Contents';
const ts = require(path.join(studio, 'tools/hvigor/hvigor/node_modules/typescript'));
const tick = () => new Promise(resolve => setImmediate(resolve));
const id = () => crypto.randomUUID().toUpperCase();
const bytes = data => new Uint8Array(data);
const binary = array => Buffer.from(array);
const spki = key => key.export({format:'der', type:'spki'});
const pin = key => crypto.createHash('sha256').update(publicPoint(spki(key))).digest('hex').toUpperCase();
const publicKey = key => ({ key, getEncoded: () => ({data:bytes(spki(key))}) });
const pair = (pub,priv) => ({
  pubKey: publicKey(pub),
  priKey: {
    key:priv, clearMem() { this.key = undefined; },
    getEncodedDer(format) {
      assert.equal(format,'PKCS8');
      return {data:bytes(priv.export({format:'der',type:'pkcs8'}))};
    }
  }
});
const cryptoFramework = {
  createAsyKeyGenerator(name) {
    assert.equal(name,'ECC256');
    return {
      async generateKeyPair(){
        const keys=crypto.generateKeyPairSync('ec',{namedCurve:'prime256v1'});
        return pair(keys.publicKey,keys.privateKey);
      },
      async convertKey(pub,priv){
        return pair(crypto.createPublicKey({format:'der',type:'spki',key:pub.data}),
          crypto.createPrivateKey({format:'der',type:'pkcs8',key:priv.data}));
      }
    };
  },
  createMd(name) {
    const hash=crypto.createHash(name);
    return { async update({data}) { hash.update(data); }, async digest() { return {data:bytes(hash.digest())}; } };
  },
  createRandom(){ return {async generateRandom(n){return {data:bytes(crypto.randomBytes(n))};}}; },
  createSign(alg) {
    assert.equal(alg,'ECC256|SHA256');
    return {async init(key){this.key=key.key;}, async sign({data}){return {data:bytes(crypto.sign('sha256',data,this.key))};}};
  }
};
const cert = {
  EncodingFormat:{FORMAT_DER:0,FORMAT_PEM:1},
  async createX509Cert({data,encodingFormat}){
    assert.equal(encodingFormat,0);
    const x=new crypto.X509Certificate(data);
    return {getPublicKey:()=>publicKey(x.publicKey),async verify(pub){assert(x.verify(pub.key));}};
  }
};
const util = {
  generateRandomUUID:id,
  Base64Helper:class {
    encodeToStringSync(b){return binary(b).toString('base64');}
    decodeSync(s){return bytes(Buffer.from(s,'base64'));}
  }
};
const swift = cp.execFileSync('.build/harmony/loopback',['--profile'],{encoding:'utf8'}).split('\n');
const der = Buffer.from(swift[0],'base64');
const server = new crypto.X509Certificate(der);
const mac = {v:'1',kind:'m',id:id(),pk:pin(server.publicKey),addr:'192.168.52.10'};
const phoneAddress='192.168.52.20';
const attrs = fields => Object.entries(fields).map(([key,value])=>({key,value:Array.from(Buffer.from(value))}));
const record = (fields, tag=fields.id)=>({serviceName:'NearDesk-'+tag, serviceType:'_neardesk._udp',port:5353,serviceAttribute:attrs(fields)});
const unpack = service => Object.fromEntries(service.serviceAttribute.map(a=>[a.key, Buffer.from(a.value).toString()]));
const frame = new Uint8Array([2,0,0,0,18, 0,0,0,0,0,2,0,2,0x67,0x42,0x68,0x91,0,0,0,2,0x65,9]);
const sendSignal=(socket,m)=>socket.emit('message',{message:signal(JSON.stringify(m)).buffer});
function harness() {
  const env = {assets:new Map(),net:71,vpn:false,sockets:[],withdrawn:[],writes:[],render:[],intervals:new Set(),
    expired:false,decoderRunning:false,validated:false,loaded:new Map(),address:phoneAddress};
  const name=map=>binary(map.get('alias')).toString();
  const asset = {
    Tag:{ALIAS:'alias',SECRET:'secret',RETURN_TYPE:'return',ACCESSIBILITY:'access',SYNC_TYPE:'sync'},
    Accessibility:{DEVICE_UNLOCKED:2},SyncType:{NEVER:0},ReturnType:{ALL:0},ErrorCode:{NOT_FOUND:24000002},
    async query(query){
      if(env.locked) throw {code:24000006};
      if(!env.assets.has(name(query)))throw {code:24000002};
      return [new Map([['secret',bytes(env.assets.get(name(query)))]])];
    },
    async add(map){
      assert.equal(map.get('access'),2);assert.equal(map.get('sync'),0);assert(!env.assets.has(name(map)));
      assert(map.get('secret').length<=1024);
      env.assets.set(name(map),bytes(map.get('secret')));
    },
    async update(query,changes){
      assert(env.assets.has(name(query)));assert(changes.get('secret').length<=1024);
      env.assets.set(name(query),bytes(changes.get('secret')));
    }
  };
  const connection = {
    getDefaultNetSync:()=>({netId:env.net}),
    getNetCapabilitiesSync:()=>({bearerTypes:env.vpn?[4]:[1],networkCap:env.vpn?[]:[15]}),
    getConnectionPropertiesSync:()=>({linkAddresses:[{address:{address:env.address},prefixLength:24}]}),
    NetBearType:{BEARER_WIFI:1},NetCap:{NET_CAPABILITY_NOT_VPN:15}
  };
  const mdns = {
    createDiscoveryService(_,type){
      assert.equal(type,'_neardesk._udp');
      env.scan=new class extends EventEmitter {
        startSearchingMDNS(){this.live=true;}
        stopSearchingMDNS(){this.live=false;}
        off(event){this.removeAllListeners(event);}
      }();
      return env.scan;
    },
    async resolveLocalService(_,info){return info;},
    async addLocalService(_,service){
      assert.equal(service.serviceType,'_nd-request._udp');
      env.request=unpack(service);
      if(env.holdPublish) await new Promise(resolve=>{env.publish=resolve;});
      return service;
    },
    async removeLocalService(_,info){env.withdrawn.push(unpack(info).ticket);}
  };
  class Socket extends EventEmitter {
    async bind(local){assert.equal(local.address,phoneAddress);this.local=local;}
    async connect(config){
      this.remote=config.address;
      assert.equal(this.remote.address,mac.addr);
      assert.equal(config.skipRemoteValidation,false);
      const options=config.secureOptions;
      assert.equal(options.isBidirectionalAuthentication,true);
      assert.deepEqual(options.protocols,['TLSv1.3']);
      assert.deepEqual(new crypto.X509Certificate(options.ca[0]).raw,der);
      const client=new crypto.X509Certificate(options.cert);
      assert(client.checkPrivateKey(crypto.createPrivateKey(options.key)));
      assert.equal(pin(client.publicKey),env.request.pk);
      if(env.earlyPing) sendSignal(this,{ping:{}});
      if(env.holdTLS)await new Promise(resolve=>{env.handshake=resolve;});
    }
    async getProtocol(){return env.badVersion?'TLSv1.2':'TLSv1.3';}
    async getRemoteAddress(){return this.remote;}
    async getLocalAddress(){return this.local;}
    async getRemoteCertificate(){
      const data=bytes(der);
      if(env.badRemote)data[data.length-1]^=1;
      if(env.pem)return {data:bytes(binary(server.toString())),encodingFormat:1};
      return {data,encodingFormat:0};
    }
    async send(data){assert(!this.closed);env.writes.push(JSON.parse(binary(data).subarray(5).toString()));}
    async close(){this.closed=true;}
  }
  const socket = {
    constructTLSSocketInstance(){const tls=new Socket();env.sockets.push(tls);return tls;},
    Protocol:{TLSv13:'TLSv1.3'}
  };
  const decoder = {
    start(surface,width,height,rate){assert.deepEqual([surface,width,height,rate],['88',1280,800,30]);return env.decoderRunning=true;},
    push(data,seq,config,key){
      assert(env.decoderRunning);
      if(!config){assert(key);env.frame=seq;}
      return 1;
    },
    poll(){return env.render.shift()??-1;},
    stop(){env.decoderRunning=false;}
  };
  const mocks = {
    '@kit.ArkTS':{util}, '@kit.AssetStoreKit':{asset}, '@kit.CryptoArchitectureKit':{cryptoFramework},
    '@kit.BasicServicesKit':{systemDateTime:{getUptime:()=>env.expired?8500:100, TimeType:{STARTUP:0}}},
    '@kit.DeviceCertificateKit':{cert}, '@kit.NetworkKit':{connection,mdns,socket},'libneardesk.so':decoder
  };
  const read = mod => {
    if(Object.hasOwn(mocks,mod))return mocks[mod];
    if(mod.startsWith('../core/'))return require('../../.build/harmony/core/'+path.basename(mod));
    assert(/^[.][/](Client|Channel|Player|Identity|Bonjour)$/.test(mod));
    if(env.loaded.has(mod))return env.loaded.get(mod);
    const file = path.join(__dirname,'../entry/src/main/ets/platform',mod+'.ets');
    const exports={};env.loaded.set(mod,exports);
    const js=ts.transpileModule(fs.readFileSync(file,'utf8'),{compilerOptions:{
      target:ts.ScriptTarget.ES2020,module:ts.ModuleKind.CommonJS,esModuleInterop:false
    }}).outputText;
    const run=vm.compileFunction(js,['require','exports','setInterval','clearInterval','setTimeout','clearTimeout'],{filename:file});
    // Deterministic single-threaded timers, no sleeps or external callbacks.
    run(read,exports,(fn,delay)=>{const t={fn,delay,valueOf:()=>1};env.intervals.add(t);return t;},
      t=>env.intervals.delete(t),(fn,delay)=>{env.deadline={fn,delay,valueOf:()=>1};return env.deadline;},
      t=>{if(env.deadline===t)env.deadline=null;});
    return exports;
  };
  // ArkTS uses numeric timer IDs. The fake handles coerce to a positive ID.
  env.fire=delay=>{for(const t of [...env.intervals])if(t.delay===delay)t.fn();};
  const {Client,Phase,foreground}=read('./Client');
  const client=new Client({},state=>{env.ui=state;});
  env.client=client;env.phase=Phase;env.bg=foreground;foreground.owner=client;
  env.identity=read('./Identity');
  env.pick=async()=>{
    await client.browse();
    assert.equal(env.ui.phase,Phase.Browse);
    env.scan.emit('serviceFound',record(mac)); await tick();
    assert.equal(env.ui.macs.length,1);
    await client.choose(env.ui.macs[0]);await tick();
    assert.equal(env.request.x,'leaf1');
  };
  env.reply=async(changes={})=>{
    const req=env.request;
    const fields={...mac,kind:'r',x:'leaf1',ticket:req.ticket,until:req.until,port:'50001',
      c0:swift[0].slice(0,220),c1:swift[0].slice(220,440),c2:swift[0].slice(440),...changes};
    env.scan.emit('serviceFound',record(fields,req.ticket));await tick();
  };
  return env;
}

test('phone entry, tap, dual verification, menu, render, revoke, remember, reconnect and forget',async()=>{
  const e=harness(),c=e.client;
  e.earlyPing=true;e.pem=true;
  await e.pick();
  assert.equal(e.ui.phase,e.phase.Check);
  const phone=e.ui.phone;
  await e.reply();
  assert.equal(e.sockets.length,0);
  c.confirm();await tick();
  assert.equal(e.ui.phase,e.phase.Approval);
  assert.deepEqual(e.writes,[{request:{}},{pong:{}}]);
  assert.deepEqual(e.withdrawn,[e.request.ticket]);
  const tls=e.sockets[0];
  const display={id:id(),main:true,builtIn:true,width:1440,height:900};
  sendSignal(tls,{displayOptions:{_0:[display]}});
  assert.equal(e.ui.phase,e.phase.Choose);
  c.select(display);
  sendSignal(tls,JSON.parse(swift[2]));
  const firstId=e.ui.sessionId;
  tls.emit('message',{message:frame.buffer});await tick();
  assert.equal(e.frame,undefined);assert.equal(e.assets.size,1);
  c.attach('88',firstId);
  assert.equal(e.frame,0);assert.equal(e.ui.control,false);assert.equal(e.ui.visible,false);
  assert.equal(e.writes.length,3);
  e.render.push(0);e.fire(8);await tick();
  assert.equal(e.assets.size,2);assert.deepEqual(e.writes.at(-1),{displayed:{_0:0}});
  assert(e.ui.visible);assert(!e.ui.control);
  sendSignal(tls,{permission:{_0:id()}});
  const old=c.session;
  const lease=e.ui.lease;
  assert(e.ui.control);
  c.touch.resize(390,700);c.touch.down([new Point(195,350)],10);c.touch.move([new Point(220,350)]);
  c.touch.resize(720,290);c.touch.up(50);await tick();
  assert.deepEqual(e.writes.slice(-3).map(m=>Object.keys(m.pointer._1)[0]),['down','drag','up']);
  sendSignal(tls,{permission:{}});
  assert(!e.ui.control);
  assert(!old.key(lease,'enter'));
  e.bg.stop();await tick();
  assert(!e.decoderRunning && tls.closed);
  assert.equal(e.ui.phase,e.phase.Idle);
  assert(!old.pointer(lease,'down',1,1));
  const ticket=e.request.ticket;
  await e.pick();
  assert.equal(e.ui.phone,phone);
  assert.equal(e.ui.phase,e.phase.Waiting);
  assert.notEqual(e.request.ticket,ticket);
  await e.reply();
  assert.equal(e.ui.phase,e.phase.Approval);
  c.detach(firstId);tls.emit('close');
  assert.equal(e.ui.phase,e.phase.Approval);
  sendSignal(e.sockets[1],{declined:{}});
  assert.equal(e.ui.phase,e.phase.Idle);
  assert(e.ui.note.includes('拒绝'));
  await c.browse();await c.remove(mac.pk);await tick();
  assert.deepEqual(e.ui.saved,[]);
  await e.pick();
  assert.equal(e.ui.phase,e.phase.Check);
  c.stop('');
});
test('cancel before pending registration completes removes only that ticket',async()=>{
  const e=harness(),c=e.client;e.holdPublish=true;
  await c.browse();
  e.scan.emit('serviceFound',record(mac));await tick();
  const pending=c.choose(e.ui.macs[0]); await tick();
  const old=e.scan;
  e.bg.stop();e.publish();await pending;
  old.emit('serviceFound',record(mac)); await tick();
  assert.equal(e.ui.phase,e.phase.Idle);
  assert.deepEqual(e.withdrawn,[e.request.ticket]);assert.equal(e.sockets.length,0);
});
test('handshake cancellation and late completion cannot issue a viewing request',async()=>{
  const e=harness();e.holdTLS=true;
  await e.pick();e.client.confirm();await e.reply();
  assert.equal(e.ui.phase,e.phase.Connecting);
  e.bg.stop();e.handshake();await tick();
  assert.equal(e.writes.length,0);
  assert(e.sockets[0].closed);
});
test('TLS downgrade, different peer leaf, invalid signature and corrupt TXT never authorize or send',async()=>{
  for(const scenario of ['badVersion','badRemote','invalidSignature','badMac']){
    const e=harness();e[scenario]=true;
    await e.pick();e.client.confirm();
    const altered=Buffer.from(der);altered[altered.length-2]^=3;
    await e.reply(scenario==='badMac'?{pk:'A'.repeat(64)}:scenario==='invalidSignature'?
      {c2:altered.toString('base64').slice(440)}:{});
    assert.equal(e.ui.phase,e.phase.Idle);
    assert.equal(e.assets.size,1);assert.equal(e.writes.length,0);
    if(e.sockets.length)assert(e.sockets[0].closed);
  }
});
test('never reconnect on VPN, changed route, missing response or lost heartbeat',async()=>{
  const e=harness();e.vpn=true;
  await e.client.browse();
  assert.equal(e.ui.phase,e.phase.Idle);assert(!e.scan);
  e.vpn=false;await e.pick();e.net++;e.fire(1000);
  assert.equal(e.ui.phase,e.phase.Idle);assert.equal(e.withdrawn.length,1);
  await e.pick();e.deadline.fn();
  assert.equal(e.ui.phase,e.phase.Idle);
  await e.pick();e.client.confirm();await e.reply();
  assert.equal(e.ui.phase,e.phase.Approval);
  e.expired=true;e.fire(500);
  assert.equal(e.ui.phase,e.phase.Idle);
  assert(e.sockets[0].closed);
});
test('protected storage is owner-bound, bounded, and does not reset on lock or missing key',async()=>{
  const e=harness();
  const phone=await e.identity.phonePin();
  const peer=i=>crypto.createHash('sha256').update('Mac '+i).digest('hex').toUpperCase();
  for(let i=0;i<15;i++)await e.identity.remember(phone,peer(i));
  assert.equal((await e.identity.remembered(phone)).length,15);
  await assert.rejects(e.identity.remember(phone,peer(15)));
  await assert.rejects(e.identity.remembered(peer(1)));
  await e.identity.forget(phone,peer(1));
  await e.identity.remember(phone,peer(15));
  e.locked=true;await assert.rejects(e.identity.phonePin());e.locked=false;
  assert.equal(await e.identity.phonePin(),phone);
  e.assets.delete('neardesk.device.v1');
  await assert.rejects(e.identity.phonePin());
  assert(!e.assets.has('neardesk.device.v1'));
});

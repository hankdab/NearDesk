'use strict';
// A test adapter, not the shipping stack. Run on the Mac against the Swift
// debug-only loopback. OS implementations replace CryptoArchitectureKit,
// NetworkKit and AVCodec only in this process, not inside the HAP.
const assert = require('node:assert/strict');
const cp = require('node:child_process');
const crypto = require('node:crypto');
const tls = require('node:tls');
const { once } = require('node:events');
const { createInterface } = require('node:readline');
const cert = require('../../.build/harmony/core/Certificate');
const { Tap, Mac, Lan } = require('../../.build/harmony/core/Discovery');
const { Packets, Session, signal } = require('../../.build/harmony/core/Protocol');
const { Touch, Point } = require('../../.build/harmony/core/Touch');
const uuid = () => crypto.randomUUID().toUpperCase();
const pin = spki => crypto.createHash('sha256').update(cert.publicPoint(spki)).digest('hex').toUpperCase();
const exportPub = key => key.export({ type: 'spki', format: 'der' });
function phoneIdentity() {
  const pair = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const spki = exportPub(pair.publicKey);
  const tbs = cert.phoneTBS(spki, crypto.randomBytes(16), Date.now());
  const der = cert.signedPhone(tbs, crypto.sign('sha256', tbs, pair.privateKey));
  const client = new crypto.X509Certificate(der);
  assert(client.verify(pair.publicKey));
  cert.checkProfile(der, spki, '', Date.now());
  return { phone: pin(spki), cert: client.toString(), key: pair.privateKey.export({type:'pkcs8',format:'pem'}) };
}
const loopback = '.build/harmony/loopback';
function validateServer(der, mac) {
  const server = new crypto.X509Certificate(der);
  const spki = exportPub(server.publicKey);
  cert.checkProfile(der, spki, mac.address, Date.now());
  assert.equal(pin(spki), mac.pin);
  assert(server.verify(server.publicKey));
  assert.equal(server.checkHost('mac.neardesk.invalid'), 'mac.neardesk.invalid');
  assert.equal(server.checkIP(mac.address), mac.address);
  return server;
}
function decode(frames) {
  // Independently validate Annex B from the actual macOS VideoToolbox encoder.
  const expected = 1280 * 800;
  const result = cp.spawnSync('ffmpeg', ['-v', 'error', '-xerror', '-threads', '1',
    '-f', 'h264', '-i', 'pipe:0', '-an', '-pix_fmt', 'gray', '-f', 'rawvideo', 'pipe:1'],
    {input: Buffer.concat(frames), timeout: 3000, maxBuffer: expected * 6});
  assert.equal(result.status, 0, result.stderr?.toString());
  assert.equal(result.stdout.length, (frames.length - 1) * expected);
}
async function run(decline) {
  const child = cp.spawn(loopback, decline ? ['--decline'] : [], {stdio:['pipe','pipe','inherit']});
  const exited = once(child,'exit');
  const lines = createInterface({input:child.stdout})[Symbol.asyncIterator]();
  const line = async () => {
    const result = await lines.next();
    assert(!result.done, 'unexpected host shutdown');
    return result.value;
  };
  const timeout = setTimeout(() => child.kill(), 18000);
  let socket;
  try {
    const local = new Lan('192.168.52.20', 24, 5);
    const mac = new Mac(JSON.parse(await line()), local);
    const phone = phoneIdentity();
    const request = new Tap(mac, local, phone.phone, uuid(), Date.now());
    child.stdin.end(JSON.stringify(request.request()) + '\n');
    const reply = request.match(JSON.parse(await line()), Date.now());
    const der = Buffer.from(reply.certificate, 'base64');
    const server = validateServer(der, mac);
    assert.throws(() => validateServer(der, { ...mac, pin: phone.phone }));
    assert.throws(() => validateServer(der, { ...mac, address: '192.168.52.21' }));
    const altered = Buffer.from(der);
    altered[altered.length - 1] ^= 1;
    assert.throws(() => validateServer(altered, mac));
    const options = { host:'127.0.0.1', port: reply.port, servername: 'mac.neardesk.invalid',
      minVersion:'TLSv1.3', maxVersion:'TLSv1.3', ca: server.toString(), rejectUnauthorized:true };
    if (!decline) {
      for (const credentials of [phoneIdentity(), {}]) {
        // Require the host to refuse a wrong key or missing client cert. A
        // TLS 1.3 client's secureConnect alone is not evidence of acceptance.
        await new Promise((resolve, reject) => {
          const bad = tls.connect({...options, ...credentials});
          const timer = setTimeout(() => { bad.destroy(); reject(new Error('host did not reject invalid identity')); }, 3000);
          bad.on('secureConnect', () => bad.write(signal('{"request":{}}')));
          bad.on('data', () => reject(new Error('unauthorized peer received data')));
          bad.on('error', () => {});
          bad.on('close', () => { clearTimeout(timer); resolve(); });
        });
      }
      console.log('PASS Mac rejected wrong and absent TLS client credentials before any application data');
    }
    socket = tls.connect({...options, ...phone});
    await once(socket, 'secureConnect');
    assert(socket.authorized && socket.getProtocol() === 'TLSv1.3');
    assert(cert.equal(socket.getPeerCertificate().raw, der));
    const packets = new Packets();
    const frames = [];
    let controls = false, declined = false, finished = false;
    const terminate = () => {
      if (finished) return;
      finished = true;
      socket.end(signal('{"end":{}}'));
    };
    const session = new Session({
      send: bytes => socket.write(bytes),
      displays: list => { assert.equal(list.length, 1); assert(session.select(list[0].id)); },
      viewing: format => {
        assert(format.demo && format.keyboard && format.rightClick && format.rate === 30);
        assert.equal(session.lease(), -1);
      },
      video: frame => {
        if (finished) return;
        if (!frames.length) frames.push(frame.config);
        frames.push(frame.bytes);
        decode(frames);
        session.rendered(frame.number);
        if (controls && frame.number >= 2) terminate();
      },
      first: () => assert.equal(session.lease(), -1),
      permission: granted => {
        assert(granted);
        const touch = new Touch(session);
        touch.resize(390, 750);
        touch.down([new Point(195,375)], 1);
        touch.move([new Point(210,380)]);
        touch.resize(763,300);
        touch.move([new Point(200,320)]);
        touch.up(40);
        touch.down([new Point(350,100)], 50);
        touch.down([new Point(350,100), new Point(370,110)], 70);
        touch.up(80);
        touch.down([new Point(350,100)], 100);
        touch.down([new Point(350,100), new Point(370,110)], 110);
        touch.move([new Point(350,120), new Point(370,130)]);
        touch.up(140);
        assert(session.key(session.lease(), 'text', '鸿蒙 Hello'));
        assert(session.key(session.lease(), 'backspace'));
        assert(session.key(session.lease(), 'enter'));
        // Leaving the last drag held must trigger exactly one host cleanup on close.
        assert(session.pointer(session.lease(), 'down', 111, 222));
        controls = true;
      },
      ended: refused => { declined = refused; }
    });
    session.start();
    for await (const chunk of socket) {
      if (finished) continue;
      // Explicitly split the first header byte and the remaining TCP data.
      const feed = bytes => packets.feed(bytes, (kind, payload) => {
        if (!finished) session.receive(kind, payload);
      });
      feed(chunk.subarray(0,1));
      feed(chunk.subarray(1));
    }
    const events = [];
    for (;;) {
      const record = await lines.next();
      if (record.done) break;
      events.push(record.value);
    }
    assert.deepEqual(await exited, [0, null], JSON.stringify(events));
    assert.equal(declined, decline);
    if (decline) {
      assert.deepEqual(events, ['closed']);
      assert.equal(frames.length, 0);
      console.log('PASS explicit host refusal, no screen or input');
    } else {
      assert.deepEqual(events, ['rendered','down','drag','up','hover','rightClick','wheel',
        'text','backspace','enter','down','up','closed']);
      assert.equal(frames.length, 4);
      console.log('PASS TLS 1.3, Swift display choice, 3 synthetic H.264 frames decoded by ffmpeg, ACK, touch, rotate, IME and release');
    }
  } finally {
    clearTimeout(timeout);
    if (socket) socket.destroy();
    if (child.exitCode === null) child.kill();
  }
}
(async () => {
  await run(false);
  await run(true);
})().catch(error => { console.error(error); process.exitCode = 1; });

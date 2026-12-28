import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { cert } from '@kit.DeviceCertificateKit'
import { socket } from '@kit.NetworkKit'
import { isPin, requireValue } from '../core/Discovery'
import { ascii, checkProfile, equal, hex, join, phoneTBS, publicPoint, signedPhone } from '../core/Certificate'

const IDENTITY = 'neardesk.device.v1'
const TRUST = 'neardesk.trust.v1'
// One 64-byte owner pin + 15 peer pins fit Asset Store's 1024-byte ceiling.
const MAX_PEERS = 15
const base64 = new util.Base64Helper()

function alias(name: string): asset.AssetMap {
  const fields: asset.AssetMap = new Map()
  fields.set(asset.Tag.ALIAS, ascii(name))
  return fields
}

async function load(name: string): Promise<Uint8Array | undefined> {
  const attrs = alias(name)
  attrs.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
  try {
    const results = await asset.query(attrs)
    requireValue(results.length === 1)
    const data = results[0].get(asset.Tag.SECRET)
    if (data instanceof Uint8Array) return data
    throw new Error('Invalid asset')
  } catch (e) {
    if ((e as BusinessError).code === asset.ErrorCode.NOT_FOUND) return undefined
    throw new Error('Unavailable asset')
  }
}

async function store(name: string, secret: Uint8Array, update: boolean): Promise<void> {
  if (update) {
    const changes: asset.AssetMap = new Map()
    changes.set(asset.Tag.SECRET, secret)
    await asset.update(alias(name), changes)
    return
  }
  const attrs = alias(name)
  attrs.set(asset.Tag.SECRET, secret)
  attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED)
  attrs.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER)
  await asset.add(attrs)
}

function pem(label: string, data: Uint8Array): string {
  const text = base64.encodeToStringSync(data)
  let result = '-----BEGIN ' + label + '-----\n'
  for (let i = 0; i < text.length; i += 64) result += text.slice(i, i + 64) + '\n'
  return result + '-----END ' + label + '-----\n'
}
async function pin(spki: Uint8Array): Promise<string> {
  const md = cryptoFramework.createMd('SHA256')
  await md.update({ data: publicPoint(spki) })
  return hex((await md.digest()).data)
}

async function validated(der: Uint8Array, address: string, expected: string): Promise<void> {
  const leaf = await cert.createX509Cert({ data: der, encodingFormat: cert.EncodingFormat.FORMAT_DER })
  const key = leaf.getPublicKey()
  const spki = key.getEncoded().data
  checkProfile(der, spki, address, Date.now())
  requireValue(await pin(spki) === expected)
  await leaf.verify(key)
}

async function keys(): Promise<cryptoFramework.KeyPair> {
  const generator = cryptoFramework.createAsyKeyGenerator('ECC256')
  const saved = await load(IDENTITY)
  if (saved !== undefined) {
    try {
      requireValue(saved.length > 91)
      publicPoint(saved.subarray(0, 91))
      return await generator.convertKey({ data: saved.slice(0, 91) }, { data: saved.subarray(91) })
    } finally { saved.fill(0) }
  }
  // Never silently recreate a lost identity under a previous set of pairings.
  requireValue((await load(TRUST)) === undefined)
  const pair = await generator.generateKeyPair()
  const spki = pair.pubKey.getEncoded().data
  publicPoint(spki)
  const privateBytes = pair.priKey.getEncodedDer('PKCS8').data
  const record = join([spki, privateBytes])
  privateBytes.fill(0)
  try { await store(IDENTITY, record, false) } finally { record.fill(0) }
  return pair
}

export async function remembered(phone: string): Promise<string[]> {
  const bytes = await load(TRUST)
  if (bytes === undefined) return []
  requireValue(bytes.length >= 64 && bytes.length <= 64 * (1 + MAX_PEERS) && bytes.length % 64 === 0)
  let record = ''
  for (const b of bytes) record += String.fromCharCode(b)
  requireValue(record.substring(0, 64) === phone)
  const list: string[] = []
  for (let i = 64; i < record.length; i += 64) {
    const peer = record.substring(i, i + 64)
    requireValue(isPin(peer) && !list.includes(peer))
    list.push(peer)
  }
  return list
}
export async function remember(phone: string, peer: string): Promise<void> {
  requireValue(isPin(phone) && isPin(peer) && phone !== peer)
  const list = await remembered(phone)
  if (list.includes(peer)) return
  requireValue(list.length < MAX_PEERS)
  const update = list.length > 0 || (await load(TRUST)) !== undefined
  await store(TRUST, ascii(phone + list.join('') + peer), update)
}
export async function forget(phone: string, peer: string): Promise<void> {
  const list = await remembered(phone)
  requireValue(list.includes(peer))
  await store(TRUST, ascii(phone + list.filter((p: string) => p !== peer).join('')), true)
}
export async function phonePin(): Promise<string> {
  const pair = await keys()
  try { return await pin(pair.pubKey.getEncoded().data) } finally { pair.priKey.clearMem() }
}

// Supply only the exact leaf validated for this tap as a TLS trust anchor.
// No global cert store changes, no remote-validation bypass, no plain TCP.
export async function secureOptions(der: Uint8Array, ip: string, mac: string,
  phone: string): Promise<socket.TLSSecureOptions> {
  requireValue(ip.length > 0)
  await validated(der, ip, mac)
  const pair = await keys()
  try {
    const spki = pair.pubKey.getEncoded().data
    requireValue(await pin(spki) === phone)
    const random = (await cryptoFramework.createRandom().generateRandom(16)).data
    const tbs = phoneTBS(spki, random, Date.now())
    const signer = cryptoFramework.createSign('ECC256|SHA256')
    await signer.init(pair.priKey)
    const client = signedPhone(tbs, (await signer.sign({ data: tbs })).data)
    await validated(client, '', phone)
    const privateBytes = pair.priKey.getEncodedDer('PKCS8').data
    try {
      const options: socket.TLSSecureOptions = {
        ca: [pem('CERTIFICATE', der)], cert: pem('CERTIFICATE', client),
        key: pem('PRIVATE KEY', privateBytes), isBidirectionalAuthentication: true,
        protocols: [socket.Protocol.TLSv13]
      }
      return options
    } finally { privateBytes.fill(0) }
  } finally { pair.priKey.clearMem() }
}

export async function verifyConnection(tls: socket.TLSSocket, expected: Uint8Array,
  ip: string, mac: string, local: string, port: number): Promise<void> {
  requireValue(await tls.getProtocol() === socket.Protocol.TLSv13)
  const remote = await tls.getRemoteAddress()
  requireValue(remote.address === ip && remote.port === port)
  requireValue((await tls.getLocalAddress()).address === local)
  const received = await tls.getRemoteCertificate()
  let der = received.data
  if (received.encodingFormat === cert.EncodingFormat.FORMAT_PEM) {
    requireValue(der.length < 2048)
    let text = ''
    for (const b of der) text += String.fromCharCode(b)
    const match = /^-----BEGIN CERTIFICATE-----\s+([A-Za-z0-9+/=\r\n]+)-----END CERTIFICATE-----\s*$/.exec(text)
    if (!match) throw new Error('Unexpected certificate')
    der = base64.decodeSync(match[1].replace(/\s/g, ''))
  } else requireValue(received.encodingFormat === cert.EncodingFormat.FORMAT_DER)
  requireValue(equal(der, expected))
  await validated(der, ip, mac)
}

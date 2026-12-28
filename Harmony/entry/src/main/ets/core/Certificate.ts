// This file only serializes the fixed X.509 profile used by NearDesk. All key
// generation, randomness, digests, signing, signature & TLS verification belong
// to platform providers. A DNS-SD leaf must never become an anchor by itself.
import { privateIP, requireValue } from './Discovery'

export function equal(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false
  return true
}
export function join(parts: Uint8Array[]): Uint8Array {
  let n = 0
  for (const p of parts) n += p.length
  const result = new Uint8Array(n)
  let offset = 0
  for (const p of parts) {
    result.set(p, offset)
    offset += p.length
  }
  return result
}
export function ascii(text: string): Uint8Array {
  const result = new Uint8Array(text.length)
  for (let i = 0; i < text.length; ++i) {
    requireValue(text.charCodeAt(i) <= 127)
    result[i] = text.charCodeAt(i)
  }
  return result
}
export function hex(bytes: Uint8Array): string {
  let result = ''
  for (const x of bytes) result += x.toString(16).padStart(2, '0')
  return result.toUpperCase()
}
function constant(value: string): Uint8Array {
  const result = new Uint8Array(value.length / 2)
  for (let i = 0; i < result.length; i++) result[i] = parseInt(value.substr(i * 2, 2), 16)
  return result
}
function item(tag: number, payload: Uint8Array): Uint8Array {
  const n = payload.length
  requireValue(n < 65536)
  const header = n < 128 ? [tag, n] : n < 256 ? [tag, 129, n] : [tag, 130, n >> 8, n & 255]
  return join([new Uint8Array(header), payload])
}
function seq(parts: Uint8Array[]): Uint8Array { return item(48, join(parts)) }
const SPKI = constant('3059301306072A8648CE3D020106082A8648CE3D030107034200')
const ALGORITHM = constant('300A06082A8648CE3D040302')
export function publicPoint(spki: Uint8Array): Uint8Array {
  requireValue(spki.length === 91 && spki[26] === 4 && equal(spki.subarray(0, 26), SPKI))
  return spki.slice(26)
}
function time(value: number): Uint8Array {
  const iso = new Date(value).toISOString()
  requireValue(iso.slice(0, 4) >= '2000' && iso.slice(0, 4) <= '2049')
  return item(23, ascii(iso.slice(2, 19).replace(/[-T:]/g, '') + 'Z'))
}
function profile(spki: Uint8Array, serial: Uint8Array, start: number, end: number, ip: string): Uint8Array {
  publicPoint(spki)
  const server = ip.length > 0
  const alias = ascii(server ? 'mac.neardesk.invalid' : 'phone.neardesk.invalid')
  const subject = seq([item(49, seq([constant('0603550403'), item(12, alias)]))])
  const names: Uint8Array[] = [item(130, alias)]
  if (server) names.push(item(135, new Uint8Array(privateIP(ip))))
  const extensions = seq([
    constant('300C0603551D130101FF04023000'), // critical CA=false
    constant('300E0603551D0F0101FF040403020780'), // critical digitalSignature
    constant('30130603551D25040C300A06082B060105050703' + (server ? '01' : '02')),
    seq([constant('0603551D11'), item(4, seq(names))])
  ])
  return seq([constant('A003020102'), item(2, serial), ALGORITHM, subject,
    seq([time(start), time(end)]), subject, spki, item(163, extensions)])
}
export function phoneTBS(spki: Uint8Array, random: Uint8Array, now: number): Uint8Array {
  requireValue(random.length === 16)
  const serial = new Uint8Array(random)
  serial[0] = (serial[0] & 63) | 64
  return profile(spki, serial, now - 60000, now + 7200000, '')
}
export function signedPhone(tbs: Uint8Array, signature: Uint8Array): Uint8Array {
  requireValue(signature.length >= 8 && signature.length <= 72 && signature[0] === 48)
  return seq([tbs, ALGORITHM, item(3, join([new Uint8Array(1), signature]))])
}

// Reject alternate names, algorithms, roles or extensions even if the system
// trust store could otherwise validate them. Read bounded DER, then compare
// the complete TBS to the allowed profile byte for byte.
class Reader {
  data: Uint8Array
  position: number = 0
  constructor(data: Uint8Array) { this.data = data }
  take(tag: number): Uint8Array {
    requireValue(this.position + 2 <= this.data.length && this.data[this.position++] === tag)
    let n = this.data[this.position++]
    if (n >= 128) {
      const size = n - 128
      requireValue(size > 0 && size <= 2 && this.position + size <= this.data.length)
      n = this.data[this.position++]
      if (size === 2) n = n * 256 + this.data[this.position++]
      requireValue(n >= (size === 1 ? 128 : 256))
    }
    requireValue(this.position + n <= this.data.length)
    this.position += n
    return this.data.subarray(this.position - n, this.position)
  }
  end(): void { requireValue(this.position === this.data.length) }
}
function parseTime(value: Uint8Array): number {
  let s = ''
  for (let i = 0; i < value.length; i++) s += String.fromCharCode(value[i])
  requireValue(/^[0-9]{12}Z$/.test(s))
  const date = Date.UTC(2000 + Number(s.slice(0, 2)), Number(s.slice(2, 4)) - 1,
    Number(s.slice(4, 6)), Number(s.slice(6, 8)), Number(s.slice(8, 10)), Number(s.slice(10, 12)))
  requireValue(equal(time(date), item(23, value)))
  return date
}
export function checkProfile(der: Uint8Array, spki: Uint8Array, ip: string, now: number): void {
  requireValue(der.length >= 300 && der.length <= 640)
  const envelope = new Reader(der)
  const cert = new Reader(envelope.take(48))
  envelope.end()
  const raw = cert.take(48)
  requireValue(equal(item(48, cert.take(48)), ALGORITHM))
  const signature = cert.take(3)
  requireValue(signature.length >= 9 && signature.length <= 73 && signature[0] === 0)
  cert.end()
  const tbs = new Reader(raw)
  tbs.take(160)
  const serial = tbs.take(2)
  // A random 20-byte Swift serial may require a DER sign octet.
  requireValue(serial.length >= 1 && serial.length <= (serial[0] === 0 ? 21 : 20) && serial[0] < 128 &&
    (serial[0] !== 0 || (serial.length > 1 && serial[1] >= 128)))
  tbs.take(48)
  tbs.take(48)
  const validity = new Reader(tbs.take(48))
  const start = parseTime(validity.take(23))
  const end = parseTime(validity.take(23))
  validity.end()
  requireValue(start <= now && now < end && end - start <= 7260000)
  requireValue(equal(item(48, raw), profile(spki, serial, start, end, ip)))
}

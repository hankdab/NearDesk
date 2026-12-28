// DNS-SD records are untrusted. The certificate, fingerprint comparison and
// explicit local approval are independent checks performed after discovery.
export const MAC_TYPE = '_neardesk._udp'
export const REQUEST_TYPE = '_nd-request._udp'
export type Fields = Record<string, string>

export function requireValue(ok: boolean): void {
  if (!ok) throw new Error('Invalid NearDesk data')
}
export function uuid(value: string): boolean {
  return typeof value === 'string' &&
    /^[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$/.test(value)
}
export function isPin(value: string): boolean {
  return typeof value === 'string' && /^[0-9A-F]{64}$/.test(value)
}
export function privateIP(value: string): number[] {
  requireValue(typeof value === 'string' && value.length <= 15)
  const parts = value.split('.')
  const numbers = parts.map((s: string) => Number(s))
  requireValue(parts.length === 4 && numbers.join('.') === value &&
    numbers.every((n: number) => Number.isInteger(n) && n >= 0 && n <= 255))
  requireValue(numbers[0] === 10 || (numbers[0] === 172 && numbers[1] >= 16 && numbers[1] <= 31) ||
    (numbers[0] === 192 && numbers[1] === 168))
  return numbers
}
function ipv4(value: string): number {
  return privateIP(value).reduce((x: number, octet: number) => x * 256 + octet, 0)
}
export class Lan {
  address: string
  prefix: number
  netId: number
  constructor(address: string, prefix: number, netId: number) {
    requireValue(Number.isInteger(prefix) && prefix >= 8 && prefix <= 30)
    this.address = address
    this.prefix = prefix
    this.netId = netId
    this.validHost(address)
  }
  private validHost(ip: string): number {
    const size = 2 ** (32 - this.prefix)
    const n = ipv4(ip)
    requireValue(n % size !== 0 && n % size !== size - 1)
    return Math.floor(n / size)
  }
  check(other: string): void {
    requireValue(other !== this.address && this.validHost(other) === this.validHost(this.address))
  }
  matches(other: Lan): boolean {
    return this.address === other.address && this.prefix === other.prefix && this.netId === other.netId
  }
}
export class Mac {
  id: string
  pin: string
  address: string
  constructor(fields: Fields, local: Lan) {
    requireValue(Object.keys(fields).length === 5 && fields.v === '1' && fields.kind === 'm' &&
      uuid(fields.id) && isPin(fields.pk))
    local.check(fields.addr)
    this.id = fields.id
    this.pin = fields.pk
    this.address = fields.addr
  }
  title(): string {
    return 'Mac · ' + this.pin.substring(0, 6)
  }
}
export class Endpoint {
  port: number
  until: number
  certificate: string
  constructor(port: number, until: number, certificate: string) {
    this.port = port
    this.until = until
    this.certificate = certificate
  }
}
export class Tap {
  mac: Mac
  local: Lan
  phone: string
  ticket: string
  deadline: number
  constructor(mac: Mac, local: Lan, phone: string, ticket: string, now: number) {
    local.check(mac.address)
    requireValue(isPin(phone) && phone !== mac.pin && uuid(ticket))
    this.mac = mac
    this.local = local
    this.phone = phone
    this.ticket = ticket
    this.deadline = Math.floor(now / 1000) + 90
  }
  request(): Fields {
    return { v: '1', kind: 'p', id: this.mac.id, addr: this.local.address, pk: this.phone,
      ticket: this.ticket, until: String(this.deadline), x: 'leaf1' }
  }
  match(fields: Fields, now: number): Endpoint {
    requireValue(fields.v === '1' && fields.kind === 'r' && fields.x === 'leaf1' &&
      fields.id === this.mac.id && fields.ticket === this.ticket && fields.addr === this.mac.address &&
      fields.pk === this.mac.pin && /^[0-9]{4,5}$/.test(fields.port) && /^[0-9]{10}$/.test(fields.until))
    const expires = Number(fields.until)
    const port = Number(fields.port)
    requireValue(port >= 1024 && port <= 65535 && String(port) === fields.port &&
      expires <= this.deadline && expires > now / 1000 && expires <= now / 1000 + 120)
    const count = Object.keys(fields).length - 9
    requireValue(count >= 2 && count <= 4)
    let leaf = ''
    for (let i = 0; i < count; ++i) {
      const part = fields['c' + i]
      requireValue(typeof part === 'string' && part.length <= 220 && (i === count - 1 || part.length === 220))
      leaf += part
    }
    requireValue(leaf.length % 4 === 0 && /^[A-Za-z0-9+/]+={0,2}$/.test(leaf))
    return new Endpoint(port, expires, leaf)
  }
}

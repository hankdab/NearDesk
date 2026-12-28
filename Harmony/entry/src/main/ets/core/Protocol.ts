import { requireValue, uuid } from './Discovery'
import { ascii, equal, join } from './Certificate'

const MAX_FRAME = 4 * 1024 * 1024
export class Packets {
  // Incremental, bounded, single-copy reassembly. A TCP delivery is not a frame.
  private type: number = 0
  private bytes: Uint8Array = new Uint8Array(5)
  private used: number = 0
  feed(chunk: Uint8Array, consume: (kind: number, value: Uint8Array) => void): void {
    let cursor = 0
    while (cursor < chunk.length) {
      const n = Math.min(this.bytes.length - this.used, chunk.length - cursor)
      this.bytes.set(chunk.subarray(cursor, cursor + n), this.used)
      this.used += n
      cursor += n
      if (this.used !== this.bytes.length) continue
      this.used = 0
      if (this.type === 0) {
        const kind = this.bytes[0]
        const count = new DataView(this.bytes.buffer).getUint32(1, false)
        requireValue((kind === 1 || kind === 2) && count > 0 && count <= (kind === 1 ? 2048 : MAX_FRAME))
        this.type = kind
        this.bytes = new Uint8Array(count)
      } else {
        const kind = this.type
        const payload = this.bytes
        this.type = 0
        this.bytes = new Uint8Array(5)
        consume(kind, payload)
      }
    }
  }
}

export function signal(json: string): Uint8Array {
  // Swift Decodable accepts ASCII JSON escapes, including UTF-16 surrogate pairs.
  let wire = ''
  for (let i = 0; i < json.length; ++i) {
    const code = json.charCodeAt(i)
    wire += code < 128 ? json[i] : '\\u' + code.toString(16).padStart(4, '0')
  }
  requireValue(wire.length > 0 && wire.length <= 2048)
  const result = new Uint8Array(5 + wire.length)
  result[0] = 1
  new DataView(result.buffer).setUint32(1, wire.length, false)
  result.set(ascii(wire), 5)
  return result
}
export function readControl(payload: Uint8Array): string {
  requireValue(payload.length > 0 && payload.length <= 2048)
  let s = ''
  // No host-to-client message contains user text. Reject binary/invalid encodings.
  for (const ch of payload) {
    requireValue(ch >= 32 && ch <= 126)
    s += String.fromCharCode(ch)
  }
  return s
}
export interface Display {
  id: string
  width: number
  height: number
  main: boolean
  builtIn: boolean
}
interface Size { width: number; height: number; rate?: number }
interface Viewing { _0: Size; demo: boolean; rightClick?: boolean; keyboard?: boolean }
interface Menu { _0: Display[] }
interface Grant { _0?: string }
interface Incoming {
  ping?: Object
  pong?: Object
  end?: Object
  declined?: Object
  displayOptions?: Menu
  viewing?: Viewing
  permission?: Grant
}
function object(value: Object): boolean {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}
function empty(value: Object): boolean {
  return object(value) && Object.keys(value).length === 0
}
function dimension(n: number, max: number): boolean {
  return Number.isInteger(n) && n >= 128 && n <= max
}
function validateDisplays(list: Display[]): void {
  requireValue(Array.isArray(list) && list.length > 0 && list.length <= 12)
  const seen = new Set<string>()
  let main = false
  for (const item of list) {
    requireValue(object(item) && Object.keys(item).length === 5 &&
      uuid(item.id) && !seen.has(item.id) && typeof item.builtIn === 'boolean' &&
      typeof item.main === 'boolean' && !(main && item.main) &&
      dimension(item.width, 65535) && dimension(item.height, 65535))
    main = main || item.main
    seen.add(item.id)
  }
}
export class Format {
  width: number
  height: number
  rate: number
  demo: boolean
  rightClick: boolean
  keyboard: boolean
  constructor(view: Viewing) {
    const size = view._0
    requireValue(object(view) && object(size) && typeof view.demo === 'boolean' &&
      (view.rightClick === undefined || typeof view.rightClick === 'boolean') &&
      (view.keyboard === undefined || typeof view.keyboard === 'boolean'))
    this.width = size.width
    this.height = size.height
    this.rate = size.rate === undefined ? 30 : size.rate
    this.demo = view.demo
    this.rightClick = view.rightClick === true
    this.keyboard = view.keyboard === true
    requireValue(dimension(this.width, 1920) && dimension(this.height, 1920) &&
      this.width % 2 === 0 && this.height % 2 === 0 && this.width * this.height <= 1920 * 1200 &&
      (this.rate === 30 || this.rate === 60))
  }
}
export class Frame {
  number: number
  config: Uint8Array
  bytes: Uint8Array
  key: boolean
  constructor(data: Uint8Array) {
    requireValue(data.length > 8 && data.length <= MAX_FRAME)
    const view = new DataView(data.buffer, data.byteOffset, data.length)
    this.number = view.getUint32(0, false)
    const a = view.getUint16(4, false)
    const b = view.getUint16(6, false)
    requireValue(a >= 1 && b >= 1 && a <= 4096 && b <= 4096 && 8 + a + b < data.length &&
      (data[8] & 159) === 7 && (data[8 + a] & 159) === 8)
    const start = new Uint8Array([0, 0, 0, 1])
    this.config = join([start, data.subarray(8, 8 + a), start, data.subarray(8 + a, 8 + a + b)])
    this.bytes = data.slice(8 + a + b)
    const avcc = new DataView(this.bytes.buffer)
    this.key = false
    let slices = 0
    let units = 0
    let pos = 0
    while (pos < this.bytes.length) {
      requireValue(pos + 5 <= this.bytes.length && ++units <= 2048)
      const length = avcc.getUint32(pos, false)
      requireValue(length > 0 && length <= this.bytes.length - pos - 4)
      const header = this.bytes[pos + 4]
      const type = header & 31
      requireValue((header & 128) === 0 && (type === 1 || type === 5 || type === 6 || type === 9 || type === 12))
      if (type === 5 || type === 1) {
        if (slices > 0) requireValue(this.key === (type === 5))
        this.key = type === 5
        slices++
      }
      this.bytes.set(start, pos)
      pos += length + 4
    }
    requireValue(slices > 0)
  }
}

export interface Events {
  send(bytes: Uint8Array): void
  displays(list: Display[]): void
  viewing(format: Format): void
  video(frame: Frame): void
  first(): void
  permission(granted: boolean): void
  ended(declined: boolean): void
}

export function allowedText(value: string): boolean {
  if (value.length < 1 || value.length > 20 || /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(value)) return false
  for (let i = 0; i < value.length; i++) {
    const u = value.charCodeAt(i)
    if (u < 0xd800 || u > 0xdfff) continue
    if (u >= 0xdc00 || ++i >= value.length) return false
    const second = value.charCodeAt(i)
    if (second < 0xdc00 || second > 0xdfff) return false
  }
  return true
}

// No connection, TXT record or saved identity grants control. Only a rendered
// frame followed by a host grant can arm input, scoped to this exact session.
export class Session {
  private events: Events
  private opened: boolean = false
  private closed: boolean = false
  private menuSeen: boolean = false
  private choices: string[] = []
  private grant: string = ''
  private generation: number = 0
  private held: boolean = false
  private sequence: number = 0
  private pending: number[] = []
  private config: Uint8Array = new Uint8Array(0)
  format?: Format
  visible: boolean = false
  constructor(events: Events) { this.events = events }
  start(): void {
    requireValue(!this.opened && !this.closed)
    this.opened = true
    this.emit('{"request":{}}')
  }
  private emit(json: string): void {
    requireValue(this.opened && !this.closed)
    this.events.send(signal(json))
  }
  ping(): void { this.emit('{"ping":{}}') }
  close(): void {
    this.closed = true
    this.grant = ''
    this.generation++
    this.held = false
    this.visible = false
    this.pending = []
    this.choices = []
  }
  receive(kind: number, payload: Uint8Array): void {
    requireValue(this.opened && !this.closed)
    if (kind === 2) {
      const f = this.format
      if (!f) throw new Error('Unexpected video')
      requireValue(this.pending.length < (f.rate === 60 ? 4 : 2))
      const frame = new Frame(payload)
      requireValue(frame.number === this.sequence)
      if (this.config.length === 0) {
        requireValue(frame.key)
        this.config = frame.config
      } else requireValue(equal(this.config, frame.config))
      this.sequence = (this.sequence + 1) >>> 0
      this.pending.push(frame.number)
      this.events.video(frame)
      return
    }
    requireValue(kind === 1)
    const msg = JSON.parse(readControl(payload)) as Incoming
    requireValue(object(msg) && Object.keys(msg).length === 1)
    if (msg.ping !== undefined && empty(msg.ping)) { this.emit('{"pong":{}}'); return }
    if (msg.pong !== undefined && empty(msg.pong)) return
    if ((msg.end !== undefined && empty(msg.end)) ||
        (!this.format && msg.declined !== undefined && empty(msg.declined))) {
      this.close()
      this.events.ended(msg.declined !== undefined)
      return
    }
    if (msg.displayOptions && !this.format && !this.menuSeen) {
      requireValue(Object.keys(msg.displayOptions).length === 1)
      const list = msg.displayOptions._0
      validateDisplays(list)
      this.choices = list.map((display: Display) => display.id)
      this.menuSeen = true
      this.events.displays(list)
      return
    }
    if (msg.viewing && !this.format && this.choices.length === 0) {
      this.format = new Format(msg.viewing)
      this.events.viewing(this.format)
      return
    }
    if (msg.permission && this.visible && object(msg.permission)) {
      const token = msg.permission._0
      requireValue(token === undefined ? empty(msg.permission) :
        Object.keys(msg.permission).length === 1 && uuid(token))
      this.grant = token === undefined ? '' : token
      this.generation++
      // The host releases a held button locally when revoking the token.
      this.held = false
      this.events.permission(this.grant.length > 0)
      return
    }
    throw new Error('Unexpected signal')
  }
  select(id: string): boolean {
    if (this.closed || this.choices.indexOf(id) === -1) return false
    this.choices = []
    this.emit('{"selectDisplay":{"_0":"' + id + '"}}')
    return true
  }
  rendered(sequence: number): void {
    requireValue(!this.closed && this.pending.length > 0 && this.pending[0] === sequence)
    this.pending.shift()
    this.emit('{"displayed":{"_0":' + sequence + '}}')
    if (!this.visible) {
      this.visible = true
      this.events.first()
    }
  }
  lease(): number { return this.visible && this.grant.length > 0 && !this.closed ? this.generation : -1 }
  pointer(lease: number, action: string, x: number = 0, y: number = 0): boolean {
    const f = this.format
    if (!f || lease < 0 || lease !== this.lease()) return false
    let args = '{}'
    if (action === 'down' || action === 'drag' || action === 'hover') {
      if (this.held !== (action === 'drag') || !Number.isInteger(x) || !Number.isInteger(y) ||
        x < 0 || x >= f.width || y < 0 || y >= f.height) return false
      args = '{"_0":' + x + ',"_1":' + y + '}'
      if (action === 'down') this.held = true
    } else if (action === 'up' && this.held) {
      this.held = false
    } else if (action === 'wheel' && !this.held && Number.isInteger(x) && x !== 0 && Math.abs(x) <= 360) {
      args = '{"_0":' + x + '}'
    } else if (action !== 'rightClick' || this.held || !f.rightClick) return false
    this.emit('{"pointer":{"_0":"' + this.grant + '","_1":{"' + action + '":' + args + '}}}')
    return true
  }
  key(lease: number, action: string, value: string = ''): boolean {
    if (!this.format || !this.format.keyboard || this.held || lease < 0 || this.lease() !== lease) return false
    let args = '{}'
    if (action === 'text' && allowedText(value)) args = '{"_0":' + JSON.stringify(value) + '}'
    else if (action !== 'backspace' && action !== 'enter') return false
    this.emit('{"keyboard":{"_0":"' + this.grant + '","_1":{"' + action + '":' + args + '}}}')
    return true
  }
}

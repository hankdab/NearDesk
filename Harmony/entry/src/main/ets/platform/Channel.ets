import { socket } from '@kit.NetworkKit'
import { util } from '@kit.ArkTS'
import { systemDateTime } from '@kit.BasicServicesKit'
import { Tap, Endpoint, requireValue } from '../core/Discovery'
import { Packets, Session } from '../core/Protocol'
import { secureOptions, verifyConnection } from './Identity'
import { wifi } from './Bonjour'

export function uptime(): number {
  return systemDateTime.getUptime(systemDateTime.TimeType.STARTUP)
}

export class Channel {
  private tls?: socket.TLSSocket
  private session: Session
  private fail: (message: string) => void
  private packets: Packets = new Packets()
  private timer: number = -1
  private received: number = 0
  private pinged: number = 0
  private active: boolean = false
  private pending: ArrayBuffer[] = []
  private early: ArrayBuffer[] = []
  private earlyBytes: number = 0

  constructor(session: Session, fail: (message: string) => void) {
    this.session = session
    this.fail = fail
  }
  async connect(tap: Tap, endpoint: Endpoint): Promise<void> {
    const tls = socket.constructTLSSocketInstance()
    this.tls = tls
    const base64 = new util.Base64Helper()
    const leaf = base64.decodeSync(endpoint.certificate)
    requireValue(base64.encodeToStringSync(leaf) === endpoint.certificate)
    tls.on('close', () => {
      if (this.tls === tls) this.fail('Mac 已关闭连接')
    })
    tls.on('error', () => {
      if (this.tls === tls) this.fail(this.active ? '连接已中断' : '无法建立双向 TLS 连接，请检查配对与证书')
    })
    tls.on('message', (info: socket.SocketMessageInfo) => {
      if (this.tls !== tls) return
      try {
        if (this.active) this.receive(info.message)
        else {
          // The host might send a ping while getRemoteCertificate is pending.
          this.earlyBytes += info.message.byteLength
          requireValue(this.earlyBytes <= 4096 && this.early.length < 32)
          this.early.push(info.message)
        }
      } catch (_) { this.fail('收到无效的会话数据，已断开') }
    })
    const options = await secureOptions(leaf, tap.mac.address, tap.mac.pin, tap.phone)
    try {
      if (this.tls !== tls) return
      requireValue(tap.local.matches(wifi()) && Date.now() < endpoint.until * 1000)
      await tls.bind({ address: tap.local.address, port: 0, family: 1 })
      if (this.tls !== tls) return
      const config: socket.TLSConnectOptions = {
        address: { address: tap.mac.address, port: endpoint.port, family: 1 },
        // Client owns an 18 s deadline. TLSConnectOptions.timeout needs API 22.
        secureOptions: options, skipRemoteValidation: false
      }
      await tls.connect(config)
    } catch (_) {
      throw new Error('TLS handshake failed')
    } finally { options.key = '' }
    if (this.tls !== tls) return
    await verifyConnection(tls, leaf, tap.mac.address, tap.mac.pin, tap.local.address, endpoint.port)
    if (this.tls !== tls) return
    requireValue(tap.local.matches(wifi()) && Date.now() < endpoint.until * 1000)
    this.active = true
    this.received = uptime()
    this.pinged = this.received
    this.timer = setInterval(() => {
      if (this.tls !== tls) return
      try {
        const now = uptime()
        requireValue(tap.local.matches(wifi()) && now - this.received < 7000)
        if (now - this.pinged >= 1500) {
          this.pinged = now
          this.session.ping()
        }
      } catch (_) { this.fail('网络变化或 Mac 无响应，已断开') }
    }, 500)
    this.session.start()
    for (const data of this.early) this.receive(data)
    this.early = []
  }
  private receive(data: ArrayBuffer): void {
    this.packets.feed(new Uint8Array(data), (kind: number, payload: Uint8Array) => {
      if (!this.active) return
      this.received = uptime()
      this.session.receive(kind, payload)
    })
  }
  send(bytes: Uint8Array): void {
    if (!this.active || this.pending.length >= 128) { this.fail('发送队列已满，连接已关闭'); return }
    this.pending.push(bytes.buffer as ArrayBuffer)
    if (this.pending.length === 1) this.flush()
  }
  private flush(): void {
    const tls = this.tls
    if (!tls || !this.active || this.pending.length === 0) return
    try {
      tls.send(this.pending[0]).then(() => {
        if (this.tls !== tls) return
        this.pending.shift()
        this.flush()
      }).catch(() => { if (this.tls === tls) this.fail('发送失败，已断开') })
    } catch (_) { this.fail('发送失败，已断开') }
  }
  stop(): void {
    const tls = this.tls
    this.tls = undefined
    this.active = false
    if (this.timer >= 0) clearInterval(this.timer)
    this.timer = -1
    this.session.close()
    this.pending = []
    this.early = []
    if (tls) {
      try { tls.close().catch(() => {}) } catch (_) {}
    }
  }
}

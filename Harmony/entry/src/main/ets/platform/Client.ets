import { common } from '@kit.AbilityKit'
import { util } from '@kit.ArkTS'
import { Endpoint, Fields, Lan, Mac, Tap, requireValue } from '../core/Discovery'
import { Display, Events, Format, Frame, Session } from '../core/Protocol'
import { Touch } from '../core/Touch'
import { Bonjour, wifi } from './Bonjour'
import { Channel } from './Channel'
import { forget, phonePin, remember, remembered } from './Identity'
import { Player } from './Player'

export enum Phase { Idle, Browse, Check, Waiting, Connecting, Approval, Choose, Viewing }
export class State {
  phase: Phase = Phase.Idle
  note: string = '连接和 Mac 相同的私人 Wi-Fi，打开 Mac 菜单栏中的 NearDesk。'
  phone: string = ''
  selected: string = ''
  saved: string[] = []
  macs: Mac[] = []
  displays: Display[] = []
  format?: Format
  control: boolean = false
  visible: boolean = false
  lease: number = -1
  sessionId: number = 0
}

class Foreground {
  owner?: Client
  stop(): void { this.owner?.stop('已离开前台，连接已关闭') }
}
export const foreground = new Foreground()

export class Client implements Events {
  state: State = new State()
  private version: number = 0
  private changed: (state: State) => void
  private directory: Bonjour
  private records: Map<string, Mac> = new Map()
  private local?: Lan
  private tap?: Tap
  private response?: Endpoint
  private channel?: Channel
  private player?: Player
  private watchdog: number = -1
  private connecting: boolean = false
  private routeTimer: number = -1
  private persisting: Promise<void> = Promise.resolve()
  session?: Session
  touch?: Touch

  constructor(context: common.UIAbilityContext, changed: (state: State) => void) {
    this.changed = changed
    this.directory = new Bonjour(context)
  }
  private notify(): void {
    const next = new State()
    next.phase = this.state.phase
    next.note = this.state.note
    next.phone = this.state.phone
    next.selected = this.state.selected
    next.saved = this.state.saved
    next.macs = this.state.macs
    next.displays = this.state.displays
    next.format = this.state.format
    next.control = this.state.control
    next.visible = this.state.visible
    next.lease = this.state.lease
    next.sessionId = this.state.sessionId
    this.changed(next)
  }
  private deadline(ms: number, note: string): void {
    if (this.watchdog >= 0) clearTimeout(this.watchdog)
    const rev = this.version
    this.watchdog = setTimeout(() => {
      if (rev === this.version) this.stop(note)
    }, ms)
  }
  async browse(): Promise<void> {
    this.stop('')
    const rev = this.version
    this.state.phase = Phase.Browse
    this.state.note = '正在检查本机身份…'
    this.notify()
    let phone = ''
    try {
      await this.persisting
      if (rev !== this.version) return
      phone = await phonePin()
      const list = await remembered(phone)
      if (rev !== this.version) return
      this.state.phone = phone
      this.state.saved = list
    } catch (_) {
      if (rev === this.version) this.stop('无法读取系统安全存储。请解锁手机后重试，旧身份不会被替换。')
      return
    }
    try {
      const route = wifi()
      this.local = route
      this.routeTimer = setInterval(() => {
        if (this.version !== rev) return
        try { requireValue(route.matches(wifi())) } catch (_) { this.stop('网络已变化，请重新查找 Mac') }
      }, 1000)
      this.state.note = '正在查找同一 Wi-Fi 下的 Mac…'
      this.notify()
      this.directory.start((name: string, fields: Fields) => {
        if (this.version === rev) this.found(name, fields)
      }, (name: string) => {
        if (rev !== this.version) return
        this.records.delete(name)
        if (this.state.phase === Phase.Browse) this.updateList()
      })
    } catch (_) {
      this.stop('请连接私人 Wi-Fi，确认可访问局域网。暂不支持蜂窝网络、VPN 或纯 IPv6。')
    }
  }
  private updateList(): void {
    const macs: Mac[] = []
    this.records.forEach((item: Mac) => macs.push(item))
    this.state.macs = macs
    this.notify()
  }
  private found(name: string, fields: Fields): void {
    if (!this.local) return
    if (this.state.phase === Phase.Browse) {
      if (fields.kind !== 'm') return
      try {
        const mac = new Mac(fields, this.local)
        this.records.set(name, mac)
        this.updateList()
      } catch (_) {}
      return
    }
    const tap = this.tap
    if (!tap || this.connecting || this.response || fields.kind !== 'r' || fields.ticket !== tap.ticket) return
    try {
      this.response = tap.match(fields, Date.now())
      if (this.state.phase === Phase.Waiting) this.begin()
    } catch (_) { this.stop('Mac 回应与本次请求不匹配，已拒绝连接') }
  }
  async choose(mac: Mac): Promise<void> {
    const local = this.local
    if (!local || this.state.phase !== Phase.Browse ||
        !this.state.macs.some((m: Mac) => mac.id === m.id && mac.pin === m.pin && mac.address === m.address)) return
    const rev = this.version
    try {
      requireValue(local.matches(wifi()))
      const tap = new Tap(mac, local, this.state.phone, util.generateRandomUUID(false).toUpperCase(), Date.now())
      this.tap = tap
      this.state.selected = mac.pin
      this.state.phase = this.state.saved.includes(mac.pin) ? Phase.Waiting : Phase.Check
      this.state.note = '等待 Mac 确认配对…'
      this.deadline(90000, '配对超时。请确认 Mac 端包含鸿蒙兼容扩展，再重新选择。')
      this.notify()
      await this.directory.publish(tap)
    } catch (_) {
      if (this.version === rev && !this.connecting) this.stop('无法发布配对请求，请确认两端仍在同一局域网')
    }
  }
  confirm(): void {
    if (this.state.phase !== Phase.Check || !this.tap) return
    this.state.phase = Phase.Waiting
    this.notify()
    if (this.response) this.begin()
  }
  async remove(pin: string): Promise<void> {
    if (this.state.phase !== Phase.Browse || !this.state.saved.includes(pin)) return
    const phone = this.state.phone
    this.stop('正在移除本机信任…')
    const rev = this.version
    this.persisting = forget(phone, pin).catch(() => {
      if (this.version === rev) this.stop('移除失败，请检查系统安全存储')
    })
    await this.persisting
    if (this.version === rev) this.browse()
  }
  private begin(): void {
    const tap = this.tap
    const endpoint = this.response
    if (!tap || !endpoint || this.connecting || this.state.phase !== Phase.Waiting) return
    const rev = this.version
    this.connecting = true
    if (this.routeTimer >= 0) clearInterval(this.routeTimer)
    this.routeTimer = -1
    this.directory.stop()
    this.state.phase = Phase.Connecting
    this.state.note = '正在验证 Mac 和手机的身份…'
    this.notify()
    this.deadline(18000, '握手超时，请重试')
    const session = new Session(this)
    this.session = session
    this.touch = new Touch(session)
    this.player = new Player((seq: number) => {
      if (rev === this.version) session.rendered(seq)
    }, () => {
      if (rev === this.version) this.stop('H.264 解码失败，请在 Mac 选择 30 帧后重试')
    })
    const channel = new Channel(session, (note: string) => {
      if (rev === this.version) this.stop(note)
    })
    this.channel = channel
    channel.connect(tap, endpoint).then(() => {
      if (rev !== this.version || this.state.phase !== Phase.Connecting) return
      this.state.phase = Phase.Approval
      this.state.note = '已通过双向认证，等待 Mac 允许共享…'
      this.deadline(100000, '等待 Mac 共享超时')
      this.notify()
    }).catch(() => {
      if (rev === this.version) this.stop('身份验证或连接失败，请核对设备、证书和系统时间')
    })
  }
  send(bytes: Uint8Array): void { this.channel?.send(bytes) }
  displays(list: Display[]): void {
    this.state.displays = list
    this.state.phase = Phase.Choose
    this.deadline(120000, '选屏超时，已断开')
    this.notify()
  }
  select(option: Display): void {
    if (this.session?.select(option.id) && this.session) {
      this.state.phase = Phase.Approval
      this.state.note = '等待所选屏幕…'
      this.deadline(25000, '等待画面超时')
      this.notify()
    }
  }
  viewing(format: Format): void {
    this.state.phase = Phase.Viewing
    this.state.format = format
    this.state.sessionId = this.version
    this.state.note = '等待首帧'
    this.deadline(15000, '未能显示首帧，已断开')
    this.player?.start(format)
    this.notify()
  }
  attach(id: string, rev: number): void {
    if (this.version !== rev || !this.player) return
    try { this.player.attach(id) } catch (_) { this.stop('无法启动系统 H.264 解码器') }
  }
  detach(rev: number): void {
    if (this.version === rev && this.player) this.stop('显示区域已关闭，连接已断开')
  }
  video(frame: Frame): void { this.player?.submit(frame) }
  first(): void {
    if (this.watchdog >= 0) clearTimeout(this.watchdog)
    this.watchdog = -1
    this.state.visible = true
    this.state.note = '只读观看'
    this.notify()
    const tap = this.tap
    const rev = this.version
    if (!tap || this.state.saved.includes(tap.mac.pin)) return
    this.persisting = remember(tap.phone, tap.mac.pin).catch(() => {
      if (rev === this.version) {
        this.state.note = '本次未能保存配对'
        this.notify()
      }
    })
  }
  permission(granted: boolean): void {
    this.touch?.cancel()
    this.state.control = granted
    this.state.lease = this.session?.lease() ?? -1
    this.state.note = granted ? '可控制' : '只读观看'
    this.notify()
  }
  ended(declined: boolean): void { this.stop(declined ? 'Mac 已拒绝共享' : 'Mac 已结束共享') }
  stop(note: string): void {
    this.version++
    if (this.routeTimer >= 0) clearInterval(this.routeTimer)
    this.routeTimer = -1
    if (this.watchdog >= 0) clearTimeout(this.watchdog)
    this.watchdog = -1
    this.directory.stop()
    this.records.clear()
    this.player?.stop()
    this.channel?.stop()
    this.touch?.cancel()
    this.channel = undefined
    this.player = undefined
    this.session = undefined
    this.touch = undefined
    this.local = undefined
    this.tap = undefined
    this.response = undefined
    this.connecting = false
    this.state = new State()
    this.state.note = note
    this.notify()
  }
}

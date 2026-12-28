import { common } from '@kit.AbilityKit'
import { KeyboardAvoidMode } from '@kit.ArkUI'
import { Mac } from '../core/Discovery'
import { allowedText, Display, Session } from '../core/Protocol'
import { Fit, Point } from '../core/Touch'
import { Client, State as PageState, Phase, foreground } from '../platform/Client'
import { uptime } from '../platform/Channel'

const INK = '#F3F8FA'
const MUTED = '#AFBFCC'
const GREEN = '#4FE3CF'
const SURFACE = '#192736'
const BACKGROUND = '#0D1520'

@Component
struct Desktop {
  @Require client: Client
  sessionId: number = 0
  videoWidth: number = 1
  videoHeight: number = 1
  private surface: XComponentController = new XComponentController()
  @State fitWidth: number = 1
  @State fitHeight: number = 1

  private event(event: TouchEvent): void {
    const t = this.client.touch
    if (!t || this.sessionId !== this.client.state.sessionId) return
    const points = event.touches.map((v: TouchObject) => new Point(v.x, v.y))
    if (event.type === TouchType.Down) t.down(points, uptime())
    else if (event.type === TouchType.Move) t.move(points)
    else if (event.type === TouchType.Up) t.up(uptime())
    else t.cancel()
  }
  build() {
    Stack({ alignContent: Alignment.Center }) {
      XComponent({ id: 'remote', type: XComponentType.SURFACE, controller: this.surface })
        .width(this.fitWidth).height(this.fitHeight)
        .onLoad(() => this.client.attach(this.surface.getXComponentSurfaceId(), this.sessionId))
        .onDestroy(() => this.client.detach(this.sessionId))
        .hitTestBehavior(HitTestMode.None)
      Column().width('100%').height('100%').onTouch((e: TouchEvent) => this.event(e))
    }
    .width('100%').height('100%').backgroundColor('#05090D').clip(true)
    .onAreaChange((_old: Area, area: Area) => {
      const w = Number(area.width)
      const h = Number(area.height)
      if (!Number.isFinite(w) || !Number.isFinite(h)) return
      const fit = new Fit(w, h, this.videoWidth, this.videoHeight)
      this.client.touch?.resize(w, h)
      this.fitWidth = Math.max(1, fit.width)
      this.fitHeight = Math.max(1, fit.height)
    })
  }
}

@Component
struct KeyboardBar {
  @Require session: Session
  lease: number = -1
  @State draft: string = ''
  private send(): void {
    if (this.session.key(this.lease, 'text', this.draft)) this.draft = ''
  }
  build() {
    Row({ space: 5 }) {
      TextInput({ text: this.draft, placeholder: '输入后发送' })
        .layoutWeight(1).height(42).fontSize(15).maxLength(20).defaultFocus(true)
        .enableAutoFill(false).enterKeyType(EnterKeyType.Send)
        .onChange((value: string) => { this.draft = value })
        .onSubmit(() => this.send())
      Button('发送').height(40).fontSize(14).padding({ left: 12, right: 12 })
        .backgroundColor(GREEN).fontColor(BACKGROUND).enabled(allowedText(this.draft))
        .onClick(() => this.send())
      Button('退格').height(40).fontSize(14).padding({ left: 10, right: 10 })
        .backgroundColor(SURFACE).onClick(() => this.session.key(this.lease, 'backspace'))
      Button('回车').height(40).fontSize(14).padding({ left: 10, right: 10 })
        .backgroundColor(SURFACE).onClick(() => this.session.key(this.lease, 'enter'))
    }.width('100%').padding({ left: 8, right: 8, bottom: 7, top: 6 })
  }
}

@Entry
@Component
struct Index {
  @State private state: PageState = new PageState()
  @State private editing: boolean = false
  private client?: Client

  aboutToAppear(): void {
    this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE)
    this.client = new Client(this.getUIContext().getHostContext() as common.UIAbilityContext, (s: PageState) => {
      if (s.lease !== this.state.lease || s.phase !== Phase.Viewing) this.editing = false
      this.state = s
    })
    foreground.owner = this.client
  }
  onPageHide(): void { this.client?.stop('已离开前台，连接已关闭') }
  aboutToDisappear(): void {
    this.client?.stop('已断开')
    if (foreground.owner === this.client) foreground.owner = undefined
  }
  onBackPress(): boolean {
    if (this.editing) { this.editing = false; return true }
    if (this.state.phase === Phase.Idle) return false
    this.client?.stop('已断开')
    return true
  }

  @Builder
  private brand() {
    Row({ space: 10 }) {
      Image($r('app.media.app_icon')).width(38).height(38).borderRadius(10)
      Text('NearDesk').fontSize(22).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
      if (this.state.phase !== Phase.Idle) {
        Button('取消').fontSize(15).fontColor(MUTED).backgroundColor(SURFACE).height(40)
          .onClick(() => this.client?.stop('已取消连接'))
      }
    }.width('100%').margin({ bottom: 9 })
  }

  @Builder
  private heading(title: string, detail: string) {
    Column({ space: 7 }) {
      Text(title).fontSize(27).fontWeight(FontWeight.Bold).fontColor(INK)
      Text(detail).fontSize(15).fontColor(MUTED).lineHeight(23)
    }.alignItems(HorizontalAlign.Start).width('100%').margin({ top: 6, bottom: 6 })
  }

  @Builder
  private digest(title: string, value: string) {
    Column({ space: 8 }) {
      Text(title).fontColor(GREEN).fontSize(14).fontWeight(FontWeight.Medium)
      Text(value).fontFamily('monospace').fontSize(15).fontColor(INK)
        .wordBreak(WordBreak.BREAK_ALL).lineHeight(22)
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(SURFACE).borderRadius(18)
  }

  @Builder
  private primary(title: string, action: () => void) {
    Button(title).height(50).width('100%').backgroundColor(GREEN).fontColor(BACKGROUND)
      .fontSize(16).fontWeight(FontWeight.Bold).onClick(action)
  }

  @Builder
  private browser() {
    this.heading('附近的 Mac', this.state.macs.length > 0 ?
      '选择要连接的电脑。首次配对需要核对两端的设备指纹。' : this.state.note)
    ForEach(this.state.macs, (mac: Mac) => {
      Row({ space: 10 }) {
        Column({ space: 5 }) {
          Text(mac.title()).fontColor(INK).fontSize(19).fontWeight(FontWeight.Medium)
          Text(mac.address + '   ·   ' + (this.state.saved.includes(mac.pin) ? '已配对' : '新设备'))
            .fontColor(MUTED).fontSize(14)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        Text('连接  ›').fontColor(GREEN).fontSize(16)
      }.width('100%').padding(20).backgroundColor(SURFACE).borderRadius(18)
        .onClick(() => this.client?.choose(mac))
    }, (mac: Mac) => mac.id + mac.pin + mac.address)
    if (this.state.macs.length === 0) {
      Text('请在 Mac 打开「允许同一局域网的 NearDesk 发现我」，确认 Mac 端已包含鸿蒙扩展。')
        .fontSize(14).fontColor(MUTED).lineHeight(22)
    }
    Button('重新查找').fontColor(GREEN).backgroundColor(SURFACE).height(44).width('100%')
      .onClick(() => this.client?.browse())
    if (this.state.saved.length > 0) {
      Text('在本机保存的设备').fontColor(MUTED).fontSize(15).margin({ top: 12 })
      ForEach(this.state.saved, (pin: string) => {
        Row() {
          Text('Mac · ' + pin.slice(0, 6) + '…' + pin.slice(-6)).fontColor(INK).fontSize(15).layoutWeight(1)
          Button('移除').backgroundColor(SURFACE).fontColor('#FFA793').fontSize(14).height(40)
            .onClick(() => {
              this.getUIContext().showAlertDialog({
                title: '移除本机信任？', message: '下次需要重新核对指纹。请在 Mac 上单独撤销直连或移除这部手机。',
                primaryButton: { value: '取消', action: () => {} },
                secondaryButton: { value: '移除', action: () => { this.client?.remove(pin) } }
              })
            })
        }.width('100%')
      }, (pin: string) => pin)
    }
  }

  @Builder
  private home() {
    Scroll() {
      Column({ space: 14 }) {
        this.brand()
        if (this.state.phase === Phase.Idle) {
          this.heading('用手机操作 Mac', this.state.note)
          this.primary('查找附近的 Mac', () => { this.client?.browse() })
          Column({ space: 11 }) {
            Text('直板手机操作指南').fontColor(INK).fontSize(17).fontWeight(FontWeight.Medium)
            Text('横过手机，放大桌面显示区域。').fontColor(MUTED).fontSize(15)
            Text('单指点按或拖动，双指滚动或轻点右键。').fontColor(MUTED).fontSize(15)
            Text('点「键盘」输入文字，确认后再发送。').fontColor(MUTED).fontSize(15)
          }.padding(18).backgroundColor(SURFACE).borderRadius(18).width('100%')
            .alignItems(HorizontalAlign.Start).margin({ top: 12 })
          Text('仅在前台连接  ·  双向 TLS 1.3').fontColor(MUTED).fontSize(13)
        } else if (this.state.phase === Phase.Browse) {
          this.browser()
        } else if (this.state.phase === Phase.Check) {
          this.heading('核对两端指纹', '逐一比对 Mac 配对窗口中的两组完整指纹。请先在手机确认，再在 Mac 确认。')
          this.digest('Mac', this.state.selected)
          this.digest('手机', this.state.phone)
          this.primary('两组都一致，继续配对', () => { this.client?.confirm() })
          Text('首帧显示后会保存这台 Mac。指纹不一致请取消。').fontSize(14).fontColor(MUTED)
        } else if (this.state.phase === Phase.Choose) {
          this.heading('选择一块屏幕', '当前连接只会显示你选中的这一块。')
          ForEach(this.state.displays, (item: Display, i: number) => {
            Row() {
              Text((item.builtIn ? '内置屏幕' : '显示器 ' + (i + 1)) + (item.main ? ' · 主屏' : ''))
                .layoutWeight(1).fontColor(INK).fontSize(17)
              Text(item.width + ' × ' + item.height + '  ›').fontColor(GREEN).fontSize(15)
            }.padding(20).width('100%').borderRadius(18).backgroundColor(SURFACE)
              .onClick(() => this.client?.select(item))
          }, (item: Display) => item.id)
        } else {
          this.heading('正在连接', this.state.note)
          LoadingProgress().width(32).height(32).color(GREEN)
          this.digest('Mac', this.state.selected)
          this.digest('手机', this.state.phone)
        }
      }.width('100%').constraintSize({ maxWidth: 560 }).padding({ left: 20, right: 20, top: 18, bottom: 28 })
        .alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Auto)
  }

  @Builder
  private stream(client: Client, session: Session) {
    Row({ space: 8 }) {
      Text((this.state.format?.demo ? '测试 · ' : '') + this.state.note)
        .fontSize(15).fontColor(this.state.control ? GREEN : INK).layoutWeight(1)
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.state.control && this.state.format?.keyboard) {
        Button(this.editing ? '收起' : '键盘').height(38).fontSize(14).fontColor(GREEN)
          .backgroundColor(SURFACE).onClick(() => {
            client.touch?.cancel()
            this.editing = !this.editing
          })
      }
      Button('断开').height(38).fontSize(14).fontColor('#FFB59C').backgroundColor(SURFACE)
        .onClick(() => client.stop('已断开连接'))
    }.width('100%').height(50).padding({ left: 14, right: 10 })
    Desktop({ client: client, sessionId: this.state.sessionId, videoWidth: this.state.format?.width ?? 1,
      videoHeight: this.state.format?.height ?? 1 }).layoutWeight(1).width('100%')
    if (this.editing && this.state.control) {
      KeyboardBar({ session: session, lease: this.state.lease })
    }
  }

  build() {
    Column() {
      if (this.state.phase === Phase.Viewing && this.client && this.client.session) {
        this.stream(this.client, this.client.session)
      } else {
        this.home()
      }
    }.width('100%').height('100%').backgroundColor(BACKGROUND)
  }
}

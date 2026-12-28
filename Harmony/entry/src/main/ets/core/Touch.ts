import { Session } from './Protocol'

export class Point {
  x: number
  y: number
  constructor(x: number, y: number) { this.x = x; this.y = y }
}

// The view is the actual safe content area remaining after toolbar and IME.
// All units are vp here, pixels on the wire. No model, hinge or screen-ratio assumptions.
export class Fit {
  left: number
  top: number
  width: number
  height: number
  private sourceWidth: number
  private sourceHeight: number
  constructor(w: number, h: number, sourceWidth: number, sourceHeight: number) {
    const scale = Math.min(w / sourceWidth, h / sourceHeight)
    this.width = Math.min(w, sourceWidth * scale)
    this.height = Math.min(h, sourceHeight * scale)
    this.left = (w - this.width) / 2
    this.top = (h - this.height) / 2
    this.sourceWidth = sourceWidth
    this.sourceHeight = sourceHeight
  }
  map(p: Point): Point | undefined {
    const x = p.x - this.left
    const y = p.y - this.top
    if (!(this.width > 0 && this.height > 0 && x >= 0 && y >= 0 && x <= this.width && y <= this.height)) {
      return undefined
    }
    // Subtracting a fractional inset can move an exact half-pixel by one
    // floating point unit. Keep half-up rounding stable across rotations.
    return new Point(Math.round(x / this.width * (this.sourceWidth - 1) + 1e-9),
      Math.round(y / this.height * (this.sourceHeight - 1) + 1e-9))
  }
}

enum Mode { Idle, Tap, Drag, Two, Ignore }
export class Touch {
  private session: Session
  private box?: Fit
  private mode: Mode = Mode.Idle
  private lease: number = -1
  private start: Point = new Point(0, 0)
  private origin: Point = new Point(0, 0)
  private last: Point = new Point(0, 0)
  private began: number = 0
  private scrolled: boolean = false
  private width: number = 0
  private height: number = 0
  constructor(session: Session) { this.session = session }
  resize(width: number, height: number): void {
    const format = this.session.format
    if (!format || (width === this.width && height === this.height)) return
    this.cancel()
    this.width = width
    this.height = height
    this.box = new Fit(width, height, format.width, format.height)
  }
  cancel(): void {
    const release = this.mode === Mode.Drag
    this.mode = Mode.Idle
    if (release) this.session.pointer(this.lease, 'up')
    this.lease = -1
  }
  private ignore(): void {
    this.cancel()
    this.mode = Mode.Ignore
  }
  down(points: Point[], now: number): void {
    if (points.length === 1) {
      this.cancel()
      const origin = this.box?.map(points[0])
      this.lease = this.session.lease()
      if (!origin || this.lease < 0) { this.ignore(); return }
      this.start = points[0]
      this.origin = origin
      this.began = now
      this.mode = Mode.Tap
      return
    }
    if (points.length === 2 && this.mode === Mode.Tap && this.box?.map(points[0]) && this.box.map(points[1])) {
      this.start = this.center(points)
      this.last = this.start
      this.scrolled = false
      this.mode = Mode.Two
      return
    }
    this.ignore()
  }
  private center(points: Point[]): Point {
    return new Point((points[0].x + points[1].x) / 2, (points[0].y + points[1].y) / 2)
  }
  move(points: Point[]): void {
    if (this.mode === Mode.Idle || this.mode === Mode.Ignore) return
    if (this.lease !== this.session.lease()) { this.ignore(); return }
    if (this.mode === Mode.Two && points.length === 2) {
      if (!this.box?.map(points[0]) || !this.box.map(points[1])) { this.ignore(); return }
      const p = this.center(points)
      if (Math.hypot(p.x - this.start.x, p.y - this.start.y) > 5) this.scrolled = true
      const dy = Math.round(p.y - this.last.y)
      if (this.scrolled && dy !== 0) {
        this.session.pointer(this.lease, 'wheel', Math.max(-360, Math.min(360, dy)))
        this.last = p
      }
      return
    }
    if (points.length !== 1 || this.mode === Mode.Two) { this.ignore(); return }
    const p = this.box?.map(points[0])
    if (!p) { this.ignore(); return }
    if (this.mode === Mode.Tap) {
      if (Math.hypot(points[0].x - this.start.x, points[0].y - this.start.y) <= 5) return
      if (!this.session.pointer(this.lease, 'down', this.origin.x, this.origin.y)) { this.ignore(); return }
      this.mode = Mode.Drag
    }
    this.session.pointer(this.lease, 'drag', p.x, p.y)
  }
  up(now: number): void {
    if (this.lease === this.session.lease()) {
      if (this.mode === Mode.Tap && this.session.pointer(this.lease, 'down', this.origin.x, this.origin.y)) {
        this.session.pointer(this.lease, 'up')
      } else if (this.mode === Mode.Two && !this.scrolled && now - this.began < 350 &&
          this.session.format?.rightClick) {
        const p = this.box?.map(this.start)
        if (p && this.session.pointer(this.lease, 'hover', p.x, p.y)) this.session.pointer(this.lease, 'rightClick')
      }
    }
    this.cancel()
  }
}

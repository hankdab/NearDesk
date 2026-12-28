import * as decoder from 'libneardesk.so'
import { Format, Frame } from '../core/Protocol'
import { requireValue } from '../core/Discovery'

// Deliberately bounded by Session's 2/4-picture window. Never acknowledge
// network receipt, input submission, or a Surface that has been destroyed.
export class Player {
  private active: boolean = false
  private stream?: Format
  private surface: string = ''
  private queue: Frame[] = []
  private configured: boolean = false
  private timer: number = -1
  private rendered: (seq: number) => void
  private failed: () => void

  constructor(rendered: (seq: number) => void, failed: () => void) {
    this.rendered = rendered
    this.failed = failed
  }
  attach(surface: string): void {
    requireValue(!this.active && /^[0-9]{1,20}$/.test(surface))
    this.surface = surface
    this.begin()
  }
  start(format: Format): void {
    this.stream = format
    this.begin()
  }
  private begin(): void {
    const f = this.stream
    if (!f || this.surface.length === 0 || this.active) return
    this.active = decoder.start(this.surface, f.width, f.height, f.rate)
    requireValue(this.active)
    this.timer = setInterval(() => {
      try { this.pump() } catch (_) { this.failed() }
    }, 8)
    this.pump()
  }
  submit(frame: Frame): void {
    requireValue(this.queue.length < 4)
    this.queue.push(frame)
    this.pump()
  }
  private pump(): void {
    if (!this.active) return
    for (let i = 0; i < 4 && this.active; ++i) {
      const output = decoder.poll()
      requireValue(output >= -1)
      if (output === -1) break
      this.rendered(output)
    }
    while (this.queue.length > 0 && this.active) {
      const frame = this.queue[0]
      if (!this.configured) {
        const result = decoder.push(frame.config.buffer, frame.number, true, false)
        requireValue(result >= 0)
        if (result === 0) return
        this.configured = true
      }
      const result = decoder.push(frame.bytes.buffer, frame.number, false, frame.key)
      requireValue(result >= 0)
      if (result === 0) return
      this.queue.shift()
    }
  }
  stop(): void {
    if (this.timer >= 0) clearInterval(this.timer)
    this.timer = -1
    if (this.active) decoder.stop()
    this.active = false
    this.surface = ''
    this.stream = undefined
    this.queue = []
    this.configured = false
  }
}

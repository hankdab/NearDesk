import { common } from '@kit.AbilityKit'
import { connection, mdns } from '@kit.NetworkKit'
import { Fields, Lan, MAC_TYPE, REQUEST_TYPE, Tap, requireValue } from '../core/Discovery'

export function wifi(): Lan {
  try {
    const net = connection.getDefaultNetSync()
    const caps = connection.getNetCapabilitiesSync(net)
    requireValue(caps.bearerTypes.length === 1 && caps.bearerTypes[0] === connection.NetBearType.BEARER_WIFI &&
      caps.networkCap?.includes(connection.NetCap.NET_CAPABILITY_NOT_VPN) === true)
    const links = connection.getConnectionPropertiesSync(net).linkAddresses
    for (const link of links) {
      if (link.address.address.includes(':')) continue
      return new Lan(link.address.address, link.prefixLength, net.netId)
    }
  } catch (_) { throw new Error('Wi-Fi network unavailable') }
  throw new Error('No local IPv4')
}

function read(info: mdns.LocalServiceInfo): Fields {
  const attrs = info.serviceAttribute
  if (!attrs || attrs.length < 5 || attrs.length > 13) throw new Error('Invalid TXT')
  const fields: Fields = {}
  let total = 0
  for (const attr of attrs) {
    requireValue(/^(v|kind|id|addr|pk|ticket|until|port|x|c[0-3])$/.test(attr.key) &&
      fields[attr.key] === undefined && attr.value.length > 0 && attr.value.length <= 220)
    let text = ''
    for (const c of attr.value) {
      requireValue(c >= 33 && c <= 126)
      text += String.fromCharCode(c)
    }
    total += attr.key.length + text.length + 2
    requireValue(total <= 1100)
    fields[attr.key] = text
  }
  return fields
}

export class Bonjour {
  private context: common.UIAbilityContext
  private scan?: mdns.DiscoveryService
  private service?: mdns.LocalServiceInfo
  private instances: Map<string, number> = new Map()
  private counter: number = 0
  private publishing: number = 0
  constructor(context: common.UIAbilityContext) { this.context = context }
  start(found: (name: string, fields: Fields) => void, lost: (name: string) => void): void {
    this.stop()
    const browser = mdns.createDiscoveryService(this.context, MAC_TYPE)
    this.scan = browser
    browser.on('serviceLost', (info: mdns.LocalServiceInfo) => {
      if (this.scan !== browser) return
      this.instances.delete(info.serviceName)
      lost(info.serviceName)
    })
    browser.on('serviceFound', (info: mdns.LocalServiceInfo) => {
      const name = info.serviceName
      if (this.scan !== browser || !name.startsWith('NearDesk-') || name.length > 63 ||
        this.instances.size >= 32 || this.instances.has(name)) return
      const rev = ++this.counter
      this.instances.set(name, rev)
      mdns.resolveLocalService(this.context, info).then((resolved: mdns.LocalServiceInfo) => {
        if (this.scan !== browser || this.instances.get(name) !== rev || resolved.serviceName !== name) return
        found(name, read(resolved))
      }).catch(() => {
        if (this.instances.get(name) === rev) this.instances.delete(name)
      })
    })
    browser.startSearchingMDNS()
  }
  async publish(tap: Tap): Promise<void> {
    const fields = tap.request()
    const attrs: mdns.ServiceAttribute[] = []
    for (const key of Object.keys(fields)) {
      const bytes: number[] = []
      for (let i = 0; i < fields[key].length; ++i) bytes.push(fields[key].charCodeAt(i))
      attrs.push({ key: key, value: bytes })
    }
    const rev = ++this.publishing
    const info: mdns.LocalServiceInfo = {
      serviceName: 'NearDesk-' + tap.ticket, serviceType: REQUEST_TYPE, port: 5353, serviceAttribute: attrs
    }
    try {
      const published = await mdns.addLocalService(this.context, info)
      if (rev !== this.publishing) {
        await mdns.removeLocalService(this.context, published)
        return
      }
      this.service = published
    } catch (_) { throw new Error('Could not publish tap') }
  }
  stop(): void {
    this.publishing++
    const service = this.service
    this.service = undefined
    if (service) {
      try { mdns.removeLocalService(this.context, service).catch(() => {}) } catch (_) {}
    }
    const scan = this.scan
    this.scan = undefined
    this.instances.clear()
    if (scan) {
      try { scan.off('serviceFound'); scan.off('serviceLost'); scan.stopSearchingMDNS() } catch (_) {}
    }
  }
}

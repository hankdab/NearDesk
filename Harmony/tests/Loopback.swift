// Debug-only macOS adapter for the offline Node protocol test. No LAN
// interfaces, mDNS registration, system permissions or real input sources.
import Foundation
import Network
import Security
@testable import NearDeskKit

@main final class Loopback {
    static var window: PairingWindow?
    static var session: HostingSession?
    static var demo: DemoSource?
    static func line(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    static func main() throws {
        let hostLAN = LocalAddress(ip: IPv4Address("192.168.52.10")!, mask: 0xffffff00)
        let phoneLAN = LocalAddress(ip: IPv4Address("192.168.52.20")!, mask: 0xffffff00)
        let base = try SessionIdentity(.mac)
        let identity = try base.boundForTLS(to: hostLAN)
        let beacon = try Nearby.mac(on: hostLAN, identity: base)
        let encoder = JSONEncoder()
        func send<T: Encodable>(_ object: T) {
            line(String(decoding: try! encoder.encode(object), as: UTF8.self))
        }
        if CommandLine.arguments.contains("--profile") {
            line(identity.publicDER.base64EncodedString())
            send(Signal.permission(nil))
            send(Signal.viewing(VideoSize(width: 1280, height: 800), demo: true, rightClick: true, keyboard: true))
            send(Signal.pointer(UUID(), .down(20, 42)))
            return
        }
        send(beacon.fields)
        guard let requestLine = readLine(), requestLine.utf8.count <= 1024,
              let fields = try? JSONDecoder().decode([String:String].self, from: Data(requestLine.utf8)),
              let request = Nearby.parse(fields, on: [hostLAN]), request.requestsLeaf,
              request.address == phoneLAN.text, beacon.matches(request) else { exit(2) }
        let pairing = try PairingWindow.testHost(identity: identity, phone: request.pin)
        window = pairing
        pairing.onInvite = { invite in
            let synthetic = Invitation(address: hostLAN.text, port: invite.port, mac: identity.fingerprint,
                                       phone: request.pin, deadline: invite.deadline)
            let ready = try! beacon.ready(for: request, invitation: synthetic)
            send(NWTXTRecord(try! ready.announcement(leaf: identity)).dictionary)
        }
        pairing.onError = { _ in exit(3) }
        pairing.onAccept = { peer in
            let host = HostingSession(accepted: peer)
            session = host
            let source = DemoSource(framesPerSecond: 30)
            demo = source
            host.onRequest = {
                if CommandLine.arguments.contains("--decline") { host.decline(); return }
                let display = DisplayOption(width: 1280, height: 800, builtIn: true, main: true)
                try! host.presentDisplays([display]) { selected in
                    guard selected == display.id else { exit(4) }
                    try! host.approve(format: source.size, display: CGRect(origin: .zero, size: source.size.size),
                                      demo: true) { event in
                        switch event {
                        case .hover: line("hover")
                        case .down: line("down")
                        case .drag: line("drag")
                        case .up: line("up")
                        case .rightClick: line("rightClick")
                        case .wheel: line("wheel")
                        case .keyboard(.text(let value)):
                            guard value == "鸿蒙 Hello" else { exit(5) }
                            line("text")
                        case .keyboard(.backspace): line("backspace")
                        case .keyboard(.enter): line("enter")
                        }
                    }
                    source.onImage = { host.offer($0) }
                    source.start()
                }
            }
            host.onFirstPicture = {
                line("rendered")
                host.setControl(true)
            }
            host.onClose = { reason in
                line(reason == .closed ? "closed" : "failed")
                exit(reason == .closed ? 0 : 6)
            }
        }
        try pairing.start()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(7) }
        RunLoop.main.run()
    }
}

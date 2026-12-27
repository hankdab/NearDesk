#if os(macOS) && DEBUG
import Foundation
import NearDeskKit

// A dedicated integration harness. The app's real capture and mouse services
// are not linked. Only the simulator runner and this process exchange public
// one-use pairing values through a temporary directory.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let input = directory.appendingPathComponent("phone")
let output = directory.appendingPathComponent("invitation")
var window: PairingWindow?
var host: HostingSession?
var count = 0
var received = [LocalPointer]()
let demo = DemoSource(framesPerSecond: 60)
var firstPictureTime: TimeInterval?
let start = Date()

func log(_ text: String) { print(text); fflush(stdout) }
func fail(_ error: String) -> Never { log("FAIL \(error)"); exit(1) }

func startHost(_ pin: Fingerprint) throws {
    let mac = try SessionIdentity(.mac)
    let pending = try PairingWindow.testHost(identity: mac, phone: pin)
    window = pending
    pending.onInvite = { invitation in
        guard invitation.address == "127.0.0.1" else { fail("Unexpected interface") }
        log("LISTEN \(invitation.address):\(invitation.port)")
        do { try invitation.text.write(to: output, atomically: true, encoding: .utf8) }
        catch { fail(error.localizedDescription) }
    }
    pending.onError = { fail($0.localizedDescription) }
    pending.onAccept = { peer in
        let session = HostingSession(accepted: peer)
        host = session
        session.onClose = { reason in
            demo.stop()
            let decoded = session.decodedFrames
            if let firstPictureTime, decoded > 1 {
                let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - firstPictureTime)
                log(String(format: "Target %d fps, first ACK to close %.3fs, mean decoded %.2f fps",
                           demo.size.framesPerSecond, elapsed, Double(decoded - 1) / elapsed))
            }
            let kinds = received.map { command -> String in
                switch command {
                case .down: return "down"
                case .drag: return "drag"
                case .up: return "up"
                case .hover: return "hover"
                case .wheel: return "wheel"
                case .rightClick: return "rightClick"
                case .keyboard: return "keyboard"
                }
            }
            guard kinds.prefix(3) == ["down", "up", "down"], kinds.last == "up", kinds.contains("drag"),
                  kinds.filter({$0 == "up"}).count == 2, decoded >= 30 else {
                fail("\(reason.localizedDescription) pictures=\(count) events=\(kinds)")
            }
            log("PASS Mac -> iPhone Duo 1280x800 H.264, offered=\(count), decoded=\(decoded), pointer=\(kinds.count), up=2")
            exit(0)
        }
        session.onFirstPicture = {
            firstPictureTime = ProcessInfo.processInfo.systemUptime
            log("PASS authenticated TLS, decoded first picture in read-only mode")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard received.isEmpty else { fail("input before grant") }
                session.setControl(true)
                log("GRANT simulated input only")
            }
        }
        session.onRequest = {
            let only = DisplayOption(width: demo.size.width, height: demo.size.height, builtIn: true, main: true)
            do {
                try session.presentDisplays([only]) { id in
                    guard id == only.id else { fail("Wrong display") }
                    log("PASS Duo selected the one available synthetic screen")
                    startDemo()
                }
            } catch { fail(error.localizedDescription) }
        }
        func startDemo() {
            do {
                try session.approve(format: demo.size, display: CGRect(origin: .zero, size: demo.size.size), demo: true) { event in
                    received.append(event)
                    demo.receive(event)
                    switch event {
                    case .down(let p): log("DOWN \(p)")
                    case .up(let p): log("UP \(p)")
                    default: break
                    }
                }
                demo.onImage = { image in
                    count += 1
                    session.offer(image)
                }
                demo.start()
            } catch { fail(error.localizedDescription) }
        }
    }
    try pending.start()
}

let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
    guard Date().timeIntervalSince(start) < 140 else { fail("Mac probe timeout") }
    guard window == nil, let text = try? String(contentsOf: input, encoding: .utf8),
          let pin = Fingerprint(text) else { return }
    do { try startHost(pin) } catch { fail(error.localizedDescription) }
}
RunLoop.main.run()
#else
print("NearDeskProbe is available only in macOS Debug builds.")
#endif

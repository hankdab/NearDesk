import Foundation
import Network
import Darwin

setbuf(stdout, nil)
let args = CommandLine.arguments
let folder = URL(fileURLWithPath: args[1], isDirectory: true)
let mode = args[2]
let host = mode == "host" || mode == "test-host"
let test = mode == "test-host"
let creds = try Credentials(folder.appendingPathComponent(host ? "host" : mode == "wrong" ? "wrong" : "phone"))
var link: Link?
var listener: NWListener?
var sessionNumber = 0
var decide: ((String) -> Void)?
func readDecisions() {
    DispatchQueue.global().async {
        while let command = readLine() {
            DispatchQueue.main.async {
                if command == "stop" { link?.stop(); return }
                let fields = command.split(separator: " ")
                guard fields.count == 2, Int(fields[0]) == sessionNumber, let approve = decide else {
                    print("No matching pending session")
                    return
                }
                decide = nil
                approve(String(fields[1]))
            }
        }
        DispatchQueue.main.async { link?.stop(); exit(0) }
    }
}
let video = host ? packets() : []
enum Access { case pending, view, control, denied }

func serve(_ socket: NWConnection) {
    guard link == nil else { socket.cancel(); return }
    let channel = Link(socket)
    link = channel
    var desktop = Desktop()
    var pressed = false
    var access = Access.pending
    var sending = false
    var next = 0
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: .milliseconds(60))
    timer.setEventHandler { [weak channel] in
        guard access == .view || access == .control else { return }
        guard !sending else { return }
        sending = true
        channel?.send(video[next]) { sending = false }
        next = (next + 1) % video.count
    }
    timer.resume()
    channel.closed = {
        decide = nil
        timer.cancel()
        desktop.end()
        print("CLOSED released=\(pressed) access=\(access)")
        pressed = false
        access = .pending
        link = nil
    }
    channel.received = { [weak channel] message in
        guard let channel else { return }
        if case .request = message, access == .pending, decide == nil {
            sessionNumber += 1
            print("SESSION \(sessionNumber)  enter '\(sessionNumber) view', '\(sessionNumber) control' or '\(sessionNumber) deny'")
            let approve: (String) -> Void = { [weak channel] choice in
                guard let channel, channel === link, access == .pending else { return }
                switch choice {
                case "view": access = .view; channel.send(.view)
                case "control": access = .control; channel.send(.control)
                default: access = .denied; channel.send(.rejected) { channel.stop() }
                }
                print("ACCESS \(access)")
            }
            if test { approve(sessionNumber == 1 ? "deny" : sessionNumber == 3 ? "control" : "view") }
            else { decide = approve }
            return
        }
        guard access == .control else { channel.send(.blocked); return }
        func valid(_ x: Int, _ y: Int) -> Bool { (0..<640).contains(x) && (0..<360).contains(y) }
        switch message {
        case let .hover(x,y) where !pressed && valid(x,y):
            desktop.apply(.hover(CGPoint(x: x, y: y)))
        case .rightClick where !pressed:
            desktop.apply(.rightClick)
        case let .wheel(delta) where !pressed && (-360...360).contains(delta):
            desktop.apply(.wheel(delta))
        case let .down(x,y,scroll) where !pressed && valid(x,y):
            desktop.begin(CGPoint(x: x,y: y), scrolling: scroll)
            pressed = true
        case let .move(x,y) where pressed && valid(x,y):
            desktop.move(CGPoint(x: x,y: y))
        case .up where pressed:
            desktop.end()
            pressed = false
            channel.send(.released)
            return
        default: channel.send(.blocked); return
        }
        channel.send(.position(Int(desktop.cursor.x),Int(desktop.cursor.y),Int(desktop.offset)))
    }
    channel.start()
    DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak channel] in
        if access == .pending { channel?.stop() }
    }
}

func listen(_ paired: Bool) throws {
    let l = try NWListener(using: creds.parameters(server: true, paired: paired))
    listener = l
    l.newConnectionHandler = serve
    l.stateUpdateHandler = { state in
        switch state {
        case .ready: print("PORT \(l.port!.rawValue)")
        case .failed(let error): print(error); exit(1)
        default: break
        }
    }
    l.start(queue: .main)
}

func probe() {
    let c = Link(creds, UInt16(args[3])!)
    link = c
    let decoder = Decoder()
    let frames = Frames()
    var authorized = false
    var count = 0
    var step = 0
    c.closed = {
        guard !authorized && (mode == "wrong" || mode == "unpaired") else { exit(2) }
        print("PASS \(mode) closed")
        exit(0)
    }
    c.received = { msg in
        switch msg {
        case .rejected where mode == "deny": print("PASS rejected"); exit(0)
        case .view where mode == "view" || mode == "reconnect": authorized = true
        case .control where mode == "control": authorized = true
        case let .video(i,a,b,data) where authorized:
            guard count < 30 else { return }
            precondition(i == count)
            try! decoder.decode(i,a,b,data) { frames.verify($0,$1) }
            count += 1
            if count == 30 {
                frames.finish()
                print("PASS 30 decoded")
                if mode == "control" {
                    let p = Viewport(CGSize(width: 900,height: 360)).point(CGPoint(x: 450,y: 180))!
                    c.send(.down(Int(p.x),Int(p.y),false))
                } else { c.send(.hover(18,42)) }
            }
        case .blocked where count == 30 && mode != "control":
            switch step {
            case 0: step += 1; c.send(.wheel(20))
            case 1: step += 1; c.send(.down(10,10,false))
            default: print("PASS \(mode) hover, wheel and down blocked"); exit(0)
            }
        case .position(320,180,0) where step == 0: step += 1; c.send(.move(340,200))
        case .position(340,200,0) where step == 1: step += 1; c.send(.up)
        case .released where step == 2: step += 1; c.send(.down(300,190,true))
        case .position(340,200,0) where step == 3: step += 1; c.send(.move(300,130))
        case .position(340,200,60) where step == 4: step += 1; c.send(.up)
        case .released where step == 5: step += 1; c.send(.hover(185,160))
        case .position(185,160,60) where step == 6: step += 1; c.send(.wheel(-25))
        case .position(185,160,35) where step == 7: step += 1; c.send(.down(185,160,false))
        case .position(185,160,35) where step == 8: step += 1; c.send(.move(215,180))
        case .position(215,180,35) where step == 9: step += 1; c.send(.up)
        case .released where step == 10: step += 1; c.send(.hover(190,140))
        case .position(190,140,35) where step == 11: step += 1; c.send(.down(190,140,false))
        case .position(190,140,35) where step == 12: step += 1; c.send(.move(198,150))
        case .position(198,150,35) where step == 13: print("PASS direct, pad hover, wheel, drag release, resume, disconnect"); exit(0)
        default: print("Unexpected response"); exit(3)
        }
    }
    c.start()
    c.send(.request)
}
if host {
    print("Phone SHA256 \(creds.fingerprint)")
    if test { try listen(args[3] == "paired") }
    else {
        print("Confirm local simulator fingerprint with pair or quit")
        guard readLine() == "pair" else { exit(1) }
        try listen(true)
        readDecisions()
    }
} else { probe() }
if mode != "host" { DispatchQueue.main.asyncAfter(deadline: .now() + 25) { exit(4) } }
dispatchMain()

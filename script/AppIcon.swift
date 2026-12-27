// Build the NearDesk mark as native curves, at every catalog resolution.
// Run from the project root with swift script/AppIcon.swift
import AppKit
import ImageIO
import UniformTypeIdentifiers

private func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

private func render(_ output: URL, side: Int, mac: Bool) throws {
    let space = CGColorSpaceCreateDeviceRGB()
    let info: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let g = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                      bytesPerRow: side * 4, space: space, bitmapInfo: info.rawValue)!
    g.translateBy(x: 0, y: CGFloat(side))
    g.scaleBy(x: CGFloat(side)/1024, y: -CGFloat(side)/1024)
    let bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
    func gradient(_ colors: [CGColor]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    }
    func paint(_ path: CGPath, _ colors: [CGColor], from a: CGPoint, to b: CGPoint) {
        g.saveGState()
        g.addPath(path)
        g.clip()
        g.drawLinearGradient(gradient(colors), start: a, end: b,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        g.restoreGState()
    }
    func light(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ tint: Int, _ strength: CGFloat) {
        let p = point(x,y)
        g.drawRadialGradient(gradient([rgb(tint,strength),rgb(tint,0)]),
                             startCenter: p, startRadius: 0, endCenter: p, endRadius: radius, options: [])
    }
    if mac {
        g.translateBy(x: 100, y: 100)
        g.scaleBy(x: 824/1024, y: 824/1024)
        g.addPath(CGPath(roundedRect: bounds, cornerWidth: 220, cornerHeight: 220, transform: nil))
        g.clip()
    }
    paint(CGPath(rect: bounds, transform: nil), [rgb(0x003451),rgb(0x061439),rgb(0x07042E)],
          from: point(0,820), to: point(860,50))
    light(45, -25, 600, 0x24D5D8, 0.88)
    light(804, 890, 429, 0x009C99, 0.42)
    light(362, 540, 412, 0x0053DD, 0.52)
    let foot = CGMutablePath()
    foot.move(to: point(435,704))
    foot.addCurve(to: point(410,804), control1: point(433,769), control2: point(435,804))
    foot.addLine(to: point(381,804))
    foot.addCurve(to: point(345,825), control1: point(365,804), control2: point(353,811))
    foot.addQuadCurve(to: point(364,851), control: point(332,851))
    foot.addLine(to: point(660,851))
    foot.addQuadCurve(to: point(679,825), control: point(692,851))
    foot.addQuadCurve(to: point(643,804), control: point(670,804))
    foot.addLine(to: point(614,804))
    foot.addCurve(to: point(589,704), control1: point(589,804), control2: point(590,763))
    foot.closeSubpath()
    paint(foot, [rgb(0x026482),rgb(0x03CCB6),rgb(0x84FFEF),rgb(0x00D2C7)],
          from: point(507,735), to: point(514,848))
    let leaf = CGMutablePath()
    leaf.move(to: point(513,304))
    leaf.addQuadCurve(to: point(485,296), control: point(503,299))
    leaf.addLine(to: point(175,205))
    leaf.addCurve(to: point(104,258), control1: point(131,192), control2: point(104,210))
    leaf.addLine(to: point(104,645))
    leaf.addCurve(to: point(161,708), control1: point(104,682), control2: point(124,703))
    leaf.addLine(to: point(481,749))
    leaf.addQuadCurve(to: point(513,751), control: point(494,751))
    leaf.closeSubpath()
    for i in 0...1 {
        g.saveGState()
        if i == 1 { g.translateBy(x: 1024,y: 0); g.scaleBy(x: -1,y: 1) }
        let palette = i == 0 ? [0xADFAFF,0x20D9FE,0x008DFC,0x008AD7] : [0x76FFE2,0x31FBB2,0x00DD9F,0x00BAA2]
        paint(leaf, palette.map { rgb($0) }, from: point(238,191), to: point(370,762))
        g.addPath(leaf)
        g.clip()
        g.addPath(leaf)
        g.setStrokeColor(rgb(0xABFFF7,0.84))
        g.setLineWidth(14)
        g.strokePath()
        let shine = CGMutablePath()
        shine.move(to: point(80,130))
        shine.addLine(to: point(550,266))
        shine.addLine(to: point(550,347))
        shine.addQuadCurve(to: point(80,583), control: point(338,380))
        shine.closeSubpath()
        paint(shine, [rgb(0xFFFFFF,0.32),rgb(0xFFFFFF,0.01)], from: point(108,228), to: point(396,452))
        light(498, 728, 253, 0x01FCD3, 0.60)
        light(147, 210, 104, 0xFFFFFF, 0.65)
        g.restoreGState()
    }
    let cursor = CGMutablePath()
    cursor.move(to: point(646,518))
    cursor.addQuadCurve(to: point(664,505), control: point(641,495))
    cursor.addLine(to: point(834,617))
    cursor.addQuadCurve(to: point(829,639), control: point(853,632))
    cursor.addLine(to: point(777,646))
    cursor.addLine(to: point(834,732))
    cursor.addQuadCurve(to: point(831,749), control: point(841,742))
    cursor.addLine(to: point(804,767))
    cursor.addQuadCurve(to: point(787,763), control: point(793,775))
    cursor.addLine(to: point(731,675))
    cursor.addLine(to: point(704,714))
    cursor.addQuadCurve(to: point(682,711), control: point(687,734))
    cursor.closeSubpath()
    g.setShadow(offset: CGSize(width: 6, height: -14), blur: CGFloat(side)*0.024, color: rgb(0x002640,0.48))
    g.setFillColor(rgb(0xFFFEF6))
    g.addPath(cursor)
    g.fillPath()
    let sink = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(sink, g.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(sink))
}

for platform in ["Phone", "Host"] {
    let mac = platform == "Host"
    let assets = URL(fileURLWithPath: "\(platform)/Assets.xcassets")
    let folder = assets.appendingPathComponent("AppIcon.appiconset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var images = [[String:String]]()
    for point in (mac ? [16,32,128,256,512] : [1024]) {
        for scale in (mac ? [1,2] : [1]) {
            let filename = "NearDesk-\(point)@\(scale)x.png"
            try render(folder.appendingPathComponent(filename), side: point*scale, mac: mac)
            var entry = ["idiom": mac ? "mac" : "universal", "filename": filename, "size": "\(point)x\(point)"]
            if mac { entry["scale"] = "\(scale)x" } else { entry["platform"] = "ios" }
            images.append(entry)
        }
    }
    let info: [String:Any] = ["author":"xcode", "version":1]
    for dir in [assets,folder] {
        var contents: [String:Any] = ["info":info]
        if dir == folder { contents["images"] = images }
        let data = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted,.sortedKeys])
        try data.write(to: dir.appendingPathComponent("Contents.json"), options: [.atomic])
    }
}

// Draws the app icon from an SVG.
//   swift scripts/make-icon.swift ICON.svg OUT.png    full bleed, for iOS (it rounds the corners)
//   swift scripts/make-icon.swift ICON.svg OUT.icns   rounded with a margin, for the Mac
import AppKit

let args = CommandLine.arguments
guard args.count == 3, let art = NSImage(contentsOfFile: args[1]) else { fatalError("usage: make-icon ICON.svg OUT.png|OUT.icns") }
let out = URL(fileURLWithPath: args[2])

func png(_ px: Int, mac: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    let size = CGFloat(px)
    var box = NSRect(x: 0, y: 0, width: size, height: size)
    if mac { // Apple's grid: 824 of 1024, corners of 185
        box = box.insetBy(dx: size * 100 / 1024, dy: size * 100 / 1024)
        NSBezierPath(roundedRect: box, xRadius: size * 185 / 1024, yRadius: size * 185 / 1024).addClip()
    }
    art.draw(in: box)
    return rep.representation(using: .png, properties: [:])!
}

if out.pathExtension == "icns" {
    let set = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".iconset")
    try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for pt in [16, 32, 128, 256, 512] {
        try! png(pt, mac: true).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
        try! png(pt * 2, mac: true).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
    }
    let p = try! Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", "-o", out.path, set.path])
    p.waitUntilExit()
    try? FileManager.default.removeItem(at: set)
    guard p.terminationStatus == 0 else { fatalError("iconutil failed") }
} else {
    try! png(1024, mac: false).write(to: out)
}
print("wrote", out.path)

// Draws the app icon: a full disk with one block pulled out, and the space it leaves.
// Usage: swift Scripts/make-icon.swift Resources/Spacr.icns
import AppKit

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // Apple's icon grid: an 824 pt tile centred on a 1024 pt canvas.
    let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    NSColor(red: 0.95, green: 0.94, blue: 0.92, alpha: 1).setFill()
    tile.fill()
    context.restoreGState()
    NSGradient(starting: NSColor(red: 0.98, green: 0.98, blue: 0.97, alpha: 1), ending: NSColor(red: 0.88, green: 0.87, blue: 0.85, alpha: 1))!
        .draw(in: tile, angle: -90)

    let ink = NSColor(red: 0.15, green: 0.15, blue: 0.16, alpha: 1)
    let orange = NSColor(red: 0.93, green: 0.38, blue: 0.11, alpha: 1)
    let width: CGFloat = 104, gap: CGFloat = 28, bottom: CGFloat = 292, height: CGFloat = 360
    let left = 512 - (4 * width + 3 * gap) / 2
    for column in 0..<4 {
        // The third block is on its way out.
        let isLeaving = column == 2
        let rect = NSRect(x: left + CGFloat(column) * (width + gap), y: bottom + (isLeaving ? 150 : 0), width: width, height: height)
        (isLeaving ? orange : ink).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 26, yRadius: 26).fill()
    }
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(filePath: CommandLine.arguments[1])
let iconset = FileManager.default.temporaryDirectory.appending(path: "Spacr-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let iconutil = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path, "-o", output.path])
iconutil.waitUntilExit()
try FileManager.default.removeItem(at: iconset)
exit(iconutil.terminationStatus)

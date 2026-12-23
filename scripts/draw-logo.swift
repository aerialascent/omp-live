// Draws the omp logo, a pi sign with a plug, for the pill. build.sh runs this.
// Usage: swift draw-logo.swift <folder of the image set>
// The shape is omp's own icon (see Credit in README.md), in one color so the app can tint it.
import AppKit

let folder = URL(filePath: CommandLine.arguments[1])
let points = 28

/// A part of omp's icon.svg, which is 120 x 90. y goes down, like in the file.
func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ corner: Double) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: corner, yRadius: corner)
}
let solid = [box(10, 8, 100, 12, 2), box(25, 20, 12, 62, 2), box(75, 20, 12, 45, 2), box(71, 55, 20, 16, 3)]
let holes = [box(76, 59, 3, 8, 1), box(82, 59, 3, 8, 1), box(16, 12, 4, 4, 2), box(100, 12, 4, 4, 2)]

func draw(scale: Int) -> Data? {
    let size = points * scale
    guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: image) else { return nil }
    NSGraphicsContext.current = context
    // The drawing goes from 10 to 110 and from 8 to 82. Fill the width and center the height
    let zoom = Double(size) / 100
    let move = NSAffineTransform()
    move.translateX(by: -10 * zoom, yBy: Double(size) / 2 + 45 * zoom)
    move.scaleX(by: zoom, yBy: -zoom)
    move.concat()
    solid.forEach { $0.fill() }
    context.compositingOperation = .clear
    holes.forEach { $0.fill() }
    context.flushGraphics()
    return image.representation(using: .png, properties: [:])
}

do {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var images: [[String: String]] = []
    for scale in 1...3 {
        guard let png = draw(scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: folder.appending(path: "logo@\(scale)x.png"))
        images.append(["idiom": "universal", "scale": "\(scale)x", "filename": "logo@\(scale)x.png"])
    }
    let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1],
                                   "properties": ["template-rendering-intent": "template"]]
    try JSONSerialization.data(withJSONObject: contents, options: .prettyPrinted)
        .write(to: folder.appending(path: "Contents.json"))
} catch {
    print("Could not draw the logo: \(error.localizedDescription)")
    exit(1)
}

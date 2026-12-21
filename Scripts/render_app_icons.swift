import AppKit

// Rasterize the editable Chill mark for the catalog, in-app UI and site.
// Passing an output directory keeps the production catalog untouched.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let artwork = root.appendingPathComponent("design/airfoil")
let catalog = root.appendingPathComponent("Chill/Assets.xcassets/AppIcon.appiconset")
let output = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) } ?? catalog

struct Catalog: Decodable {
    struct Entry: Decodable {
        let filename: String
        let size: String
        let scale: String
    }
    let images: [Entry]
}

enum RenderError: Error {
    case invalidEntry(String)
    case cannotRender(String)
}

func render(pixels: Int) throws -> Data {
    let source = artwork.appendingPathComponent("chill-icon.svg")
    guard let icon = NSImage(contentsOf: source),
          let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw RenderError.cannotRender(source.path)
    }

    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
    icon.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw RenderError.cannotRender(source.path)
    }
    return data
}

let contents = try Data(contentsOf: catalog.appendingPathComponent("Contents.json"))
let entries = try JSONDecoder().decode(Catalog.self, from: contents).images
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for entry in entries {
    guard let width = entry.size.split(separator: "x").first.flatMap({ Int($0) }),
          let scale = Int(entry.scale.dropLast()) else {
        throw RenderError.invalidEntry(entry.filename)
    }
    let image = try render(pixels: width * scale)
    try image.write(to: output.appendingPathComponent(entry.filename), options: .atomic)
    print("Rendered \(entry.filename)")
}
if CommandLine.arguments.count == 1 {
    let mark = catalog.deletingLastPathComponent().appendingPathComponent("ChillMark.imageset")
    try render(pixels: 128).write(to: mark.appendingPathComponent("ChillMark.png"), options: .atomic)
    try render(pixels: 256).write(to: mark.appendingPathComponent("ChillMark@2x.png"), options: .atomic)
    try render(pixels: 512).write(to: root.appendingPathComponent("docs/icon.png"), options: .atomic)
}

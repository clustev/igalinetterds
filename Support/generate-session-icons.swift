import AppKit
import CoreText
import Foundation

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: generate-session-icons.swift <master.png> <output-directory>\n", stderr)
    exit(2)
}

let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

guard let source = NSImage(contentsOf: sourceURL) else {
    fatalError("Unable to load source image at \(sourceURL.path)")
}

let canvasSize = NSSize(width: 1024, height: 1024)
let iconFont = NSFont.systemFont(ofSize: 360, weight: .heavy)

for (filename, symbol) in (1...5).map({ ("session-\($0).png", String($0)) }) + [("session-plus.png", "+")] {
    let icon = NSImage(size: canvasSize)
    icon.lockFocus()
    NSGraphicsContext.current?.imageInterpolation = .high
    source.draw(in: NSRect(x: 48, y: 48, width: 928, height: 928))

    let ctFont = CTFontCreateWithName(iconFont.fontName as CFString, iconFont.pointSize, nil)
    var character = symbol.utf16.first!
    var glyph = CGGlyph()
    guard CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1),
          let glyphPath = CTFontCreatePathForGlyph(ctFont, glyph, nil),
          let context = NSGraphicsContext.current?.cgContext else {
        fatalError("Unable to draw session icon symbol \(symbol)")
    }
    let bounds = glyphPath.boundingBoxOfPath
    context.saveGState()
    context.translateBy(x: 56 - bounds.minX, y: 68 - bounds.minY)
    context.setFillColor(NSColor(calibratedRed: 0.02, green: 0.10, blue: 0.14, alpha: 1).cgColor)
    for step in 0..<24 {
        let angle = CGFloat(step) * .pi / 12
        context.saveGState()
        context.translateBy(x: 12 * cos(angle), y: 12 * sin(angle))
        context.addPath(glyphPath)
        context.fillPath()
        context.restoreGState()
    }
    context.setFillColor(NSColor.white.cgColor)
    context.addPath(glyphPath)
    context.fillPath()
    context.restoreGState()
    icon.unlockFocus()

    guard let tiff = icon.tiffRepresentation,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
        fatalError("Unable to encode session icon \(symbol)")
    }
    try png.write(to: outputDirectory.appendingPathComponent(filename), options: .atomic)
}

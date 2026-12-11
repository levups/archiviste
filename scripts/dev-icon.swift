// Draws the layer that marks the app icon of Archiviste Dev: an amber band reading "DEV"
// across the bottom of the 1024 pt canvas of Icon Composer, on a transparent PNG. build-app.sh
// adds it on top of a copy of Resources/AppIcon.icon for every build not signed "Archiviste
// Release", so a test build never looks like the installed app in Finder, the Dock or ⌘-Tab.
// The system clips it to the icon's shape, as any layer.
//
//   swift scripts/dev-icon.swift <out.png>
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift dev-icon.swift <out.png>\n".utf8))
    exit(2)
}

let side = 1024
guard let context = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }

// The bottom quarter, origin bottom left; a thin dark line on its top edge.
let band = CGRect(x: 0, y: 0, width: side, height: 270)
context.setFillColor(CGColor(srgbRed: 1, green: 0.72, blue: 0, alpha: 1))
context.fill(band)
context.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 0.35))
context.fill(CGRect(x: 0, y: band.maxY - 10, width: CGFloat(side), height: 10))

// The system font at its heaviest weight, centred on the letters' own outline.
let size: CGFloat = 190
let system = CTFontCreateUIFontForLanguage(.system, size, nil)!
let heavy = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(
    CTFontCopyFontDescriptor(system), [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.62]] as CFDictionary), size, nil)
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "DEV", attributes: [
    NSAttributedString.Key(kCTFontAttributeName as String): heavy,
    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
    NSAttributedString.Key(kCTKernAttributeName as String): 20,
]))
let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
// A little above the middle: the icon's rounded corners eat the bottom of the band.
context.textPosition = CGPoint(x: band.midX - bounds.midX, y: band.midY + 20 - bounds.midY)
CTLineDraw(line, context)

guard let image = context.makeImage(),
      let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(out, image, nil)
guard CGImageDestinationFinalize(out) else { exit(1) }

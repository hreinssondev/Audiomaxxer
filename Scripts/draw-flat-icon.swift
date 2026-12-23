// Draws the app icon's flat copies (FlatIcon/) from AppIcon.icon's layers.
//   swift Scripts/draw-flat-icon.swift
//
// iOS draws AppIcon.icon itself on the Home Screen. Places that don't take a flat copy, and the one
// Xcode makes has the glass rim and dark corners in it, which show inside those places' own rounded
// mask. These have a plain background to the edges; a build step puts them into the app
// (project.yml, "Flat icons").
import AppKit

let icon = "Sources/App/AppIcon.icon/Assets/", out = "FlatIcon/"

func draw(_ name: String, side: Int) {
    let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    let all = NSRect(x: 0, y: 0, width: side, height: side), scale = CGFloat(side) / 1024
    // AppIcon.icon's own gradient.
    NSGradient(starting: NSColor(displayP3Red: 0.17, green: 0.175, blue: 0.20, alpha: 1),
               ending: NSColor(displayP3Red: 0.04, green: 0.042, blue: 0.052, alpha: 1))!.draw(in: all, angle: -90)
    NSImage(contentsOfFile: icon + "Grid.svg")!.draw(in: all)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.5)
    shadow.shadowBlurRadius = 24 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    shadow.set()
    NSImage(contentsOfFile: icon + "Curve.svg")!.draw(in: all)
    NSGraphicsContext.restoreGraphicsState()
    NSImage(contentsOfFile: icon + "Nodes.svg")!.draw(in: all)
    let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: out + name))
}

draw("AppIcon60x60@2x.png", side: 120)
draw("AppIcon76x76@2x~ipad.png", side: 152)

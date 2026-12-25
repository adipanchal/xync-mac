// Renders the DMG window background: the setup wizard's galaxy photo,
// a title, and an arrow from the app to Applications.
//   swift scripts/dmg/background.swift <out-dir>   →  background.png (1x) and background@2x.png
// Layout must match scripts/dmg/settings.py: background 660×440, icons centred at (170, 236) and (490, 236).
import AppKit
import SwiftUI

let size = CGSize(width: 660, height: 440)
let iconY: CGFloat = 236, appX: CGFloat = 170, appsX: CGFloat = 490
/// Where Finder centres an icon's name below a 128-pt icon (13-pt text), measured on macOS 27.
let labelY = iconY + 84
/// Mid-tone grey (relative luminance ≈ 0.19): Finder writes the names in black in light mode and
/// in white in dark mode, and both read on this at about 4.5:1.
let tagColor = Color(red: 120 / 255, green: 120 / 255, blue: 126 / 255)

/// The setup wizard's photo of the galaxy M81 (GalaxyBackdrop in Xync/UI/SetupWizard.swift).
let photo = NSImage(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../Xync/Assets.xcassets/Galaxy.imageset/m81.jpg").standardizedFileURL)!

/// The photo in the middle of the window, dimmed behind the content, as in the wizard.
private func galaxy(_ gc: GraphicsContext, _ size: CGSize) {
    let core = UnitPoint(x: 0.516, y: 0.483)
    let w = size.width * 1.35, h = w * photo.size.height / photo.size.width
    let bounds = Path(CGRect(origin: .zero, size: size))
    gc.fill(bounds, with: .color(.black))
    gc.draw(Image(nsImage: photo).interpolation(.high),
            in: CGRect(x: size.width / 2 - core.x * w, y: size.height / 2 - core.y * h, width: w, height: h))
    var scrim = gc
    scrim.scaleBy(x: size.width, y: size.height)
    scrim.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)),
               with: .radialGradient(Gradient(stops: [.init(color: .black.opacity(0.62), location: 0), .init(color: .black.opacity(0.55), location: 0.35),
                                                      .init(color: .black.opacity(0.2), location: 0.8), .init(color: .black.opacity(0.1), location: 1)]),
                                     center: CGPoint(x: 0.5, y: 0.5), startRadius: 0, endRadius: 0.5))
}

struct Background: View {
    var body: some View {
        ZStack {
            Canvas { gc, s in
                galaxy(gc, s)
                // the arrow, between the two icons: solid
                let y = iconY - 6, x0 = appX + 92, x1 = appsX - 92
                var arrow = Path()
                arrow.move(to: CGPoint(x: x0, y: y))
                arrow.addLine(to: CGPoint(x: x1, y: y))
                arrow.move(to: CGPoint(x: x1 - 13, y: y - 11))
                arrow.addLine(to: CGPoint(x: x1, y: y))
                arrow.addLine(to: CGPoint(x: x1 - 13, y: y + 11))
                gc.stroke(arrow, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            // a tag behind each name Finder draws, so it reads in light and dark mode
            ForEach([(appX, CGFloat(80)), (appsX, CGFloat(106))], id: \.0) { x, w in
                Capsule()
                    .fill(tagColor.opacity(0.94))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    .frame(width: w, height: 22)
                    .position(x: x, y: labelY)
            }
            VStack(spacing: 6) {
                Text("Install Xync").font(.system(size: 24, weight: .semibold)).tracking(-0.2)
                Text("Drag Xync onto the Applications folder.").font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 58)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
    }
}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
MainActor.assumeIsolated {
    for scale in [1, 2] {
        let r = ImageRenderer(content: Background())
        r.scale = CGFloat(scale)
        // the renderer returns 16 bits per channel; 8 keep the DMG small
        guard let deep = r.cgImage,
              let cx = CGContext(data: nil, width: deep.width, height: deep.height, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { fatalError("render failed") }
        cx.draw(deep, in: CGRect(x: 0, y: 0, width: deep.width, height: deep.height))
        guard let cg = cx.makeImage() else { fatalError("render failed") }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = size // 72 dpi at 1x, 144 dpi at 2x
        let name = scale == 1 ? "background.png" : "background@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
        print("wrote \(name) \(cg.width)x\(cg.height)")
    }
}

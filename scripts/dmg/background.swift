// Renders the DMG window background: the setup wizard's galaxy (same drawing as GalaxyBackdrop in
// Xync/UI/SetupWizard.swift, frozen at one moment), a title, and an arrow from the app to Applications.
//   swift scripts/dmg/background.swift <out-dir>   →  background.png (1x) and background@2x.png
// Layout must match scripts/dmg/settings.py: background 660×440, icons centred at (170, 236) and (490, 236).
import AppKit
import SwiftUI

let size = CGSize(width: 660, height: 440)
let iconY: CGFloat = 236, appX: CGFloat = 170, appsX: CGFloat = 490
/// Where Finder centres an icon's name below a 128-pt icon (13-pt text), measured on macOS 27.
let labelY = iconY + 84
/// Mid-tone lavender (relative luminance ≈ 0.19): Finder writes the names in black in light mode and
/// in white in dark mode, and both read on this at about 4.5:1.
let tagColor = Color(red: 128 / 255, green: 112 / 255, blue: 176 / 255)

private func rand(_ seed: Int) -> CGFloat {
    let x = sin(Double(seed) * 12.9898 + 78.233) * 43758.5453
    return CGFloat(x - x.rounded(.down))
}

private struct Batch {
    static let levels = 12, top: CGFloat = 0.9
    var paths = [Path](repeating: Path(), count: levels)
    mutating func add(_ alpha: CGFloat, _ build: (inout Path) -> Void) {
        build(&paths[max(0, min(Self.levels - 1, Int(alpha / Self.top * CGFloat(Self.levels))))])
    }
    func fill(_ gc: GraphicsContext, _ color: Color) {
        for (i, p) in paths.enumerated() where !p.isEmpty {
            gc.fill(p, with: .color(color.opacity(Self.top * (CGFloat(i) + 0.5) / CGFloat(Self.levels))))
        }
    }
}

private struct Star { let x, y, size, speed, phase: CGFloat }
private struct Particle { let r, angle, size, brightness: CGFloat; let tone: Int }

private let stars: [Star] = (0..<180).map { i in
    Star(x: rand(i * 5), y: rand(i * 5 + 1), size: 0.4 + 1.3 * pow(rand(i * 5 + 2), 3),
         speed: 0.4 + 1.6 * rand(i * 5 + 3), phase: rand(i * 5 + 4) * 2 * .pi)
}
private let particles: [Particle] = (0..<1500).map { i in
    let arm = CGFloat(i % 3)
    let r = pow(rand(i * 7 + 100), 1.5)
    let spread = (rand(i * 7 + 101) - 0.5) * (0.9 * (1 - r) + 0.35) + (rand(i * 7 + 102) - 0.5) * 0.3
    let angle = arm * 2 * .pi / 3 + r * 4.4 + spread
    let tone = r < 0.18 ? 0 : (rand(i * 7 + 103) < 0.35 ? 2 : 1)
    return Particle(r: r, angle: angle, size: 0.5 + 1.6 * pow(rand(i * 7 + 104), 2) * (1.2 - r),
                    brightness: (0.35 + 0.65 * rand(i * 7 + 105)) * (1 - 0.55 * r), tone: tone)
}

/// One frame of the wizard's galaxy, its core at `center`.
private func galaxy(_ gc: GraphicsContext, _ size: CGSize, center: CGPoint, t: CGFloat) {
    let w = size.width, h = size.height
    gc.fill(Path(CGRect(origin: .zero, size: size)),
            with: .linearGradient(Gradient(colors: [Color(red: 0.02, green: 0.02, blue: 0.07), Color(red: 0.05, green: 0.02, blue: 0.10)]),
                                  startPoint: .zero, endPoint: CGPoint(x: w, y: h)))
    let clouds: [(Color, CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (Color(red: 0.45, green: 0.30, blue: 1.00), -0.22, -0.08, 0.42, 0),
        (Color(red: 0.85, green: 0.30, blue: 0.80), 0.24, 0.10, 0.36, 1.9),
        (Color(red: 0.25, green: 0.35, blue: 1.00), 0.05, -0.20, 0.30, 3.3),
        (Color(red: 0.60, green: 0.25, blue: 0.95), -0.05, 0.22, 0.34, 4.6),
        (Color(red: 0.95, green: 0.45, blue: 0.75), 0.36, -0.18, 0.22, 5.8),
    ]
    for (color, dx, dy, rad, ph) in clouds {
        let c = CGPoint(x: center.x + (dx + 0.03 * sin(t * 0.05 + ph)) * w, y: center.y + (dy + 0.03 * cos(t * 0.04 + ph)) * h)
        let r = rad * w
        gc.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                with: .radialGradient(Gradient(colors: [color.opacity(0.20), color.opacity(0.07), color.opacity(0)]),
                                      center: c, startRadius: 0, endRadius: r))
    }
    var starBatch = Batch()
    for s in stars {
        let tw = 0.55 + 0.45 * sin(t * s.speed + s.phase)
        let d = s.size * (0.8 + 0.3 * tw)
        starBatch.add(0.25 + 0.6 * tw * min(1, s.size)) { $0.addEllipse(in: CGRect(x: s.x * w - d, y: s.y * h - d, width: d * 2, height: d * 2)) }
    }
    starBatch.fill(gc, .white)

    let rim = w * 0.62, tilt: CGFloat = 0.42, lean: CGFloat = -0.32
    let spin = t * 0.025
    var disc = gc
    disc.translateBy(x: center.x, y: center.y)
    disc.rotate(by: .radians(Double(lean)))
    disc.scaleBy(x: 1, y: tilt)
    let core = rim * 0.55
    disc.fill(Path(ellipseIn: CGRect(x: -core, y: -core, width: core * 2, height: core * 2)),
              with: .radialGradient(Gradient(stops: [
                  .init(color: Color(red: 1, green: 0.88, blue: 1).opacity(0.40), location: 0),
                  .init(color: Color(red: 0.75, green: 0.5, blue: 1).opacity(0.18), location: 0.25),
                  .init(color: Color(red: 0.5, green: 0.35, blue: 1).opacity(0.06), location: 0.6),
                  .init(color: .clear, location: 1)]),
                                    center: .zero, startRadius: 0, endRadius: core))
    var haze = Path()
    var tones = [Batch(), Batch(), Batch()]
    for p in particles {
        let a = p.angle + spin
        let ex = cos(a) * p.r * rim, ey = sin(a) * p.r * rim * tilt
        let x = center.x + ex * cos(lean) - ey * sin(lean)
        let y = center.y + ex * sin(lean) + ey * cos(lean)
        let d = p.size
        tones[p.tone].add(p.brightness) { $0.addEllipse(in: CGRect(x: x - d, y: y - d, width: d * 2, height: d * 2)) }
        let hz = 7 + 12 * (1 - p.r)
        haze.addEllipse(in: CGRect(x: x - hz, y: y - hz * 0.7, width: hz * 2, height: hz * 1.4))
    }
    gc.drawLayer { layer in
        layer.addFilter(.blur(radius: 18))
        layer.fill(haze, with: .color(Color(red: 0.55, green: 0.40, blue: 1).opacity(0.13)))
    }
    tones[0].fill(gc, Color(red: 1, green: 0.92, blue: 1))
    tones[1].fill(gc, Color(red: 0.62, green: 0.52, blue: 1))
    tones[2].fill(gc, Color(red: 0.95, green: 0.55, blue: 0.95))
}

struct Background: View {
    var body: some View {
        ZStack {
            Canvas { gc, s in
                galaxy(gc, s, center: CGPoint(x: s.width / 2, y: iconY), t: 900)
                // the arrow, between the two icons: solid, on a soft shadow so it reads over the bright core
                let y = iconY - 6, x0 = appX + 92, x1 = appsX - 92
                var arrow = Path()
                arrow.move(to: CGPoint(x: x0, y: y))
                arrow.addLine(to: CGPoint(x: x1, y: y))
                arrow.move(to: CGPoint(x: x1 - 13, y: y - 11))
                arrow.addLine(to: CGPoint(x: x1, y: y))
                arrow.addLine(to: CGPoint(x: x1 - 13, y: y + 11))
                gc.drawLayer { layer in
                    layer.addFilter(.shadow(color: .black.opacity(0.75), radius: 7))
                    layer.stroke(arrow, with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                }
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
                Text("Install Xync").font(.system(size: 22, weight: .bold, design: .rounded))
                Text("Drag Xync onto the Applications folder.").font(.system(size: 13, weight: .medium))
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
        guard let cg = r.cgImage else { fatalError("render failed") }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = size // 72 dpi at 1x, 144 dpi at 2x
        let name = scale == 1 ? "background.png" : "background@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: outDir.appendingPathComponent(name))
        print("wrote \(name) \(cg.width)x\(cg.height)")
    }
}

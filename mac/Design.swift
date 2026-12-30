import AppKit
import SwiftUI

// The floating strip stays dark over arbitrary apps. Library surfaces adapt
// to system appearance. System label colors keep increased contrast intact.
enum TernDesign {
    static let ink = Color(rgb: 0x102421)
    static let mint = Color(rgb: 0x70EAD0)
    static let teal = Color(rgb: 0x008878)
    static let surface = Color.adaptive(light: 0xF7FAF9, dark: 0x121B1B)
    static let raised = Color.adaptive(light: 0xFFFFFF, dark: 0x213030)
    static let stroke = Color.primary.opacity(0.10)
    static let selected = Color.accentInk.opacity(0.11)
    static let display = Font.system(size: 34, weight: .semibold, design: .rounded)
    static let heading = Font.system(size: 22, weight: .semibold, design: .rounded)
    static let label = Font.system(size: 13, weight: .medium)
    static let key = Font.system(size: 12, weight: .medium, design: .rounded)
    static let gutter: CGFloat = 26
    static let radius: CGFloat = 12
    static let stripHeight: CGFloat = 48
    static let stripWidth: CGFloat = 408
    static let idleStrip = CGSize(width: 158, height: 38)
}

struct TernMark: View {
    private static let image = Bundle.main.url(forResource: "mark", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).renderingMode(.template).resizable()
        } else {
            Image(systemName: "bird.fill").resizable().scaledToFit()
        }
    }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }

    static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static let accentInk = Color.adaptive(light: 0x006A5D, dark: 0x70EAD0)
}

struct TernButton: ButtonStyle {
    enum Kind { case primary, surface, quiet }
    let kind: Kind
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TernDesign.label)
            .padding(.horizontal, kind == .quiet ? 8 : 14)
            .frame(minHeight: kind == .quiet ? 30 : 36)
            .foregroundStyle(kind == .primary ? TernDesign.ink : Color.primary)
            .background(kind == .primary ? TernDesign.mint : kind == .surface ? TernDesign.raised : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(kind == .surface ? TernDesign.stroke : .clear))
            .contentShape(Capsule())
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.65 : 1)
    }
}

struct Keycap: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(TernDesign.key)
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .frame(minWidth: 24, minHeight: 23)
            .background(TernDesign.raised, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(TernDesign.stroke))
            .shadow(color: .black.opacity(0.08), radius: 0.5, y: 1)
    }
}

// The idle signature is a static family of curves. Live levels are drawn
// separately from PCM samples, with no polling or decorative animations.
struct SoundRibbon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let gradient = Gradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .accentInk, location: 0.24),
                .init(color: TernDesign.teal, location: 0.44),
                .init(color: TernDesign.mint, location: 0.58),
                .init(color: .accentInk, location: 0.78),
                .init(color: .clear, location: 1)
            ])
            let tint = GraphicsContext.Shading.linearGradient(gradient, startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
            for i in 0...32 {
                let t = CGFloat(i) / 32
                var line = Path()
                line.move(to: CGPoint(x: 0, y: h * (0.43 + 0.14*t)))
                func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
                    line.addCurve(to: CGPoint(x: x*w,y: y*h), control1: CGPoint(x: x1*w,y: y1*h),
                                  control2: CGPoint(x: x2*w,y: y2*h))
                }
                curve(0.14, 0.22 + t*0.45, 0.17, 0.94 - t*0.88, 0.26, 0.54 - t*0.18)
                curve(0.36, -0.32 + t*1.77, 0.39, 1.14 - t*0.95, 0.50, 0.5)
                curve(0.62, -0.2 + t*1.28, 0.64, 1.26 - t*1.53, 0.75, 0.54 - t*0.12)
                curve(0.85, 0.04 + t*0.85, 0.86, 0.79 - t*0.58, 1, 0.51)
                context.opacity = 0.18 + 0.48 * abs(2*t - 1)
                context.stroke(line, with: tint, lineWidth: 0.85)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct TalkOrb: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(TernDesign.surface).frame(width: 116, height: 116)
                Circle().strokeBorder(Color.accentInk.opacity(0.20), lineWidth: 1).frame(width: 116, height: 116)
                Circle().fill(LinearGradient(colors: [Color(rgb: 0xA1F8E1), TernDesign.mint, Color(rgb: 0x49D4B7)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 94, height: 94)
                    .overlay(Circle().strokeBorder(.white.opacity(0.52)))
                    .shadow(color: TernDesign.teal.opacity(0.25), radius: 14, y: 6)
                Image(systemName: "mic.fill").font(.system(size: 37, weight: .medium)).foregroundStyle(TernDesign.ink)
            }.contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start live mode")
        .help("Start live mode")
    }
}

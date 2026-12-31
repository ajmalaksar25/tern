import AppKit
import SwiftUI

// The floating strip stays dark over arbitrary apps. Library surfaces adapt
// to system appearance. System label colors keep increased contrast intact.
enum TernDesign {
    static let ink = Color(rgb: 0x102421)
    static let mint = Color(rgb: 0x70EAD0)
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
    static let askWidth: CGFloat = 500
    static let idleStrip = CGSize(width: 158, height: 38)
}

struct TernMark: View {
    static let image = Bundle.main.url(forResource: "mark", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).renderingMode(.template).resizable()
        } else {
            Image(systemName: "bird.fill").resizable().scaledToFit()
        }
    }
}

struct TernSignature: View {
    private static let lettering = Bundle.main.url(forResource: "wordmark", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        HStack(spacing: 13) {
            TernMark().frame(width: 52, height: 52).foregroundStyle(Color.accentInk)
            if let lettering = Self.lettering {
                Image(nsImage: lettering).renderingMode(.template).resizable()
                    .frame(width: 118, height: 42)
            } else {
                Text("Tern").font(TernDesign.display)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tern")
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

import AppKit
import CortexDomain
import SwiftUI

public enum Theme {
    /// A restrained oxblood accent that reads well in light and dark appearance.
    public static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.85, green: 0.60, blue: 0.46, alpha: 1)
            : NSColor(red: 0.53, green: 0.22, blue: 0.13, alpha: 1)
    })
    /// One quiet hue per area, used on the canvas to tell kinds of record apart.
    public static func areaColor(_ area: Area) -> Color {
        switch area {
        case .research: accent
        case .library: Color(nsColor: .systemBrown)
        case .atlas: Color(nsColor: .systemTeal)
        case .education: Color(nsColor: .systemGreen)
        case .writing: Color(nsColor: .systemIndigo)
        case .inbox: Color(nsColor: .systemGray)
        case .strategy, .opportunities, .ventures, .knowledge: Color(nsColor: .systemOrange)
        }
    }

    /// Surface of panels and cards, a step off the window background in both appearances.
    public static let panel = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.045)
            : NSColor(white: 1, alpha: 0.85)
    })
    public static let hairline = Color(nsColor: .separatorColor)

    public static let supports = Color(nsColor: .systemGreen)
    public static let contradicts = Color(nsColor: .systemRed)

    public static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    public static var serifNSFont: NSFont { serifNSFont(size: 17) }
    public static func serifNSFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size)
        return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
}


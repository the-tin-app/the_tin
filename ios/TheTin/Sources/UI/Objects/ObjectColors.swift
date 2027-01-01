import SwiftUI
import UIKit

/// What the four objects are made of. The only raw colours outside the tin glyph and the twelve
/// paper tones (DESIGN.md §2): wood, steel, paper and glass have no system colour to stand in for them.
/// The parts that sit on the screen's own background have a darker self for Dark Mode.
enum ObjectColors {
    static let steel = pair(0xB9BEC6, 0x5A6069)
    static let steelLight = pair(0xDFE2E7, 0x7A818B)
    /// Inside the tin, behind the first divider.
    static let steelInside = pair(0x989CA3, 0x33363C)
    static let wood = pair(0x9A7758, 0x86684E)
    static let woodDark = pair(0x77573D, 0x624A36)
    /// The back of a lit case, and the room it stands in. Dark in both modes: the cards are the light.
    static let velvet = fixed(0x22252C)
    static let room = fixed(0x121317)
    static let lamp = fixed(0xFFE9C2)
    static let glassShelf = fixed(0xBFD9DF)
    /// A penned name plate or label.
    static let label = fixed(0xFAF5E6)
    static let page = pair(0xFFFFFF, 0x2A2C31)
    static let pageEdge = pair(0xDCDFE4, 0x3A3D43)
    static let pocket = pair(0xE9ECF0, 0x1D1F23)
    static let ringDark = fixed(0x8D939D)
    /// The edges of a stack of cards. White card stock is white in the dark too.
    static let cardEdge = fixed(0xFFFFFF)
    static let cardEdgeShade = fixed(0xDFE2E7)

    private static func fixed(_ hex: UInt32) -> Color { Color(uiColor: ui(hex)) }
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
    private static func ui(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// A polygon in the unit square, for the faces of a box.
struct Facet: Shape {
    var points: [CGPoint]

    func path(in rect: CGRect) -> Path {
        Path { p in
            p.addLines(points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
            p.closeSubpath()
        }
    }
}

/// An index divider's tab, with the small flare where it meets its sheet.
struct FolderTabShape: Shape {
    var radius: CGFloat = 8
    var flare: CGFloat = 6

    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX - flare, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - flare), control: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.minY + radius))
            p.addQuadCurve(to: CGPoint(x: r.minX + radius, y: r.minY), control: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + radius), control: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - flare))
            p.addQuadCurve(to: CGPoint(x: r.maxX + flare, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/// The penned name on a tab. Black on the pastel in both modes, because the paper stays the paper.
struct FolderTab: View {
    let name: String
    let color: Color
    var font: Font = .system(.footnote, design: .serif)

    var body: some View {
        Text(name)
            .font(font.italic().weight(.semibold))
            .foregroundStyle(.black.opacity(0.72))
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.top, 5).padding(.bottom, 4)
            .background(color, in: FolderTabShape())
    }
}

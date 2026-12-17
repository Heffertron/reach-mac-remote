import SwiftUI

/// A Mac's lid as it looks from behind when it's open: the hinge is along the bottom.
struct LidArt: View {
    let style: Preferences.LidStyle
    /// How brightly the logo shines, from 0 to 1, on the lids where it does.
    var glow = 1.0

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                LinearGradient(colors: style.metal, startPoint: .top, endPoint: .bottom)
                details(size)
                LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: .white.opacity(style.sheen), location: 0.42),
                                       .init(color: .clear, location: 0.66)], startPoint: .topLeading, endPoint: .bottomTrailing)
                logo(size).position(x: size.width / 2, y: size.height * style.logoCentre)
            }
        }
        .clipped()
    }

    private func logo(_ size: CGSize) -> some View {
        // An even number of points, so its edges land on whole pixels and stay sharp.
        LidLogo(style: style, height: max(2, (size.height * style.logoHeight / 2).rounded() * 2), glow: glow)
            .rotationEffect(.degrees(style.logoIsUpsideDown ? 180 : 0))
    }

    @ViewBuilder private func details(_ size: CGSize) -> some View {
        let line = max(0.5, size.height / 300)
        switch style {
        case .powerBookDuo:
            // Fine ridges from front to back, inside a shallow curve at each end.
            Canvas { context, size in
                let top = size.height * 0.2, bottom = size.height * 0.93, sag = size.height * 0.035
                let count = 30
                for index in 0...count {
                    let across = CGFloat(index) / CGFloat(count)
                    let x = size.width * (0.07 + 0.86 * across)
                    let bow = sag * (1 - pow(2 * across - 1, 2))
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: x, y: top - bow))
                    ridge.addLine(to: CGPoint(x: x, y: bottom + bow * 0.5))
                    context.stroke(ridge, with: .color(.black.opacity(0.3)), lineWidth: line)
                    context.stroke(ridge.offsetBy(dx: line, dy: 0), with: .color(.white.opacity(0.07)), lineWidth: line)
                }
                for (y, direction) in [(top, -1.0), (bottom, 0.5)] {
                    var edge = Path()
                    edge.move(to: CGPoint(x: size.width * 0.04, y: y))
                    edge.addQuadCurve(to: CGPoint(x: size.width * 0.96, y: y), control: CGPoint(x: size.width / 2, y: y + 2 * sag * direction))
                    context.stroke(edge, with: .color(.black.opacity(0.4)), lineWidth: line * 1.4)
                    context.stroke(edge.offsetBy(dx: 0, dy: line * 1.4), with: .color(.white.opacity(0.1)), lineWidth: line)
                }
            }
        case .powerBookG3:
            let panel = RubberPanel()
            panel.fill(LinearGradient(colors: [Color(white: 0.21), Color(red: 0.25, green: 0.26, blue: 0.255), Color(red: 0.31, green: 0.325, blue: 0.315)],
                                      startPoint: .top, endPoint: .bottom))
            panel.stroke(.black.opacity(0.65), lineWidth: line * 2.4)
            panel.stroke(.white.opacity(0.13), lineWidth: line * 0.8).offset(x: line * 1.4)
        case .iBookTangerine, .iBookBlueberry, .iBookGraphite, .iBookIndigo, .iBookKeyLime:
            let colour = style.accent
            RubberEdge()
                .fill(LinearGradient(colors: [colour.mix(with: .black, by: 0.16), colour, colour.mix(with: .white, by: 0.1)], startPoint: .top, endPoint: .center))
                .shadow(color: .black.opacity(0.22), radius: line * 3, y: line * 1.5)
            // The handle, which was also the hinge.
            VStack {
                Spacer()
                Capsule().fill(LinearGradient(colors: [colour.mix(with: .white, by: 0.25), colour.mix(with: .black, by: 0.2)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size.width * 0.62, height: size.height * 0.055)
                    .overlay { Capsule().strokeBorder(.white.opacity(0.5), lineWidth: line) }
                    .shadow(color: .black.opacity(0.3), radius: line * 2)
                    .padding(.bottom, size.height * 0.035)
            }
        case .powerBookG4:
            // A painted frame around the titanium.
            let frame = RoundedRectangle(cornerRadius: size.height * 0.085, style: .continuous).inset(by: size.height * 0.026)
            Rectangle().fill(Color(red: 0.76, green: 0.765, blue: 0.775)).mask { Rectangle().overlay { frame.blendMode(.destinationOut) }.compositingGroup() }
            frame.strokeBorder(.black.opacity(0.28), lineWidth: line)
        default:
            EmptyView()
        }
    }
}

/// The soft middle of a PowerBook G3, wide at the hinge and narrow at the front.
private struct RubberPanel: Shape {
    func path(in rect: CGRect) -> Path {
        let top = rect.minY + rect.height * 0.03, bottom = rect.minY + rect.height * 0.97
        // Half its width, as a share of half the lid's: nearly straight at the front, then one long curve out to the hinge.
        func half(_ down: CGFloat) -> CGFloat {
            let bend = min(1, max(0, (down - 0.12) / 0.62))
            return (0.42 + 0.2 * bend * bend * (3 - 2 * bend)) * rect.width / 2
        }
        let steps = (0...40).map { CGFloat($0) / 40 }
        let right = steps.map { CGPoint(x: rect.midX + half($0), y: top + (bottom - top) * $0) }
        let left = steps.reversed().map { CGPoint(x: rect.midX - half($0), y: top + (bottom - top) * $0) }
        var path = Path()
        path.addLines(right + left)
        path.closeSubpath()
        return path
    }
}

/// An iBook's coloured rubber: along the front edge, and round the corners.
private struct RubberEdge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: rect.origin)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.6))
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.2),
                      control1: CGPoint(x: rect.maxX - rect.width * 0.05, y: rect.minY + rect.height * 0.32),
                      control2: CGPoint(x: rect.midX + rect.width * 0.26, y: rect.minY + rect.height * 0.2))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.6),
                      control1: CGPoint(x: rect.midX - rect.width * 0.26, y: rect.minY + rect.height * 0.2),
                      control2: CGPoint(x: rect.minX + rect.width * 0.05, y: rect.minY + rect.height * 0.32))
        path.closeSubpath()
        return path
    }
}

private struct LidLogo: View {
    let style: Preferences.LidStyle
    let height: CGFloat
    let glow: Double

    var body: some View {
        let mark = Image(systemName: "apple.logo").resizable().scaledToFit().frame(height: height)
        switch style.logo {
        case .lit:
            ZStack {
                // Gone by half brightness, or a dim logo would be the same grey as the lid and disappear.
                mark.foregroundStyle(.black).opacity((style == .macBookWhite ? 0.3 : 0.4) * max(0, 1 - glow * 2))
                // Lit, white on white needs an edge. Dark, that edge would only make it look out of focus.
                if style == .macBookWhite { mark.foregroundStyle(.black).blur(radius: height * 0.035).opacity(0.3 * min(1, glow * 2)) }
                mark.foregroundStyle(.white).blur(radius: height * 0.16).opacity(glow * 0.85)
                mark.foregroundStyle(.white).opacity(glow)
            }
        case .plain(let colour):
            mark.foregroundStyle(LinearGradient(colors: [colour, colour.mix(with: .black, by: 0.1)], startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.35), radius: height * 0.02, y: height * 0.01)
        case .rainbow:
            // Six stripes, with the leaf in the green of the first.
            let stripes: [(Color, CGFloat)] = [(.init(red: 0.38, green: 0.73, blue: 0.27), 0.40), (.init(red: 0.99, green: 0.72, blue: 0.15), 0.52),
                                               (.init(red: 0.96, green: 0.51, blue: 0.12), 0.64), (.init(red: 0.88, green: 0.23, blue: 0.24), 0.76),
                                               (.init(red: 0.59, green: 0.24, blue: 0.59), 0.88), (.init(red: 0, green: 0.62, blue: 0.86), 1)]
            let stops = stripes.enumerated().flatMap { index, stripe in
                [Gradient.Stop(color: stripe.0, location: index == 0 ? 0 : stripes[index - 1].1), Gradient.Stop(color: stripe.0, location: stripe.1)]
            }
            mark.foregroundStyle(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.5), radius: height * 0.03)
        }
    }
}

// MARK: - Each lid

extension Preferences.LidStyle {
    enum Logo { case lit, plain(Color), rainbow }

    static let groups: [(title: String, styles: [Self])] = [
        ("Now", [.silver, .spaceBlack, .midnight, .starlight, .skyBlue, .blush, .citrus, .indigo]),
        ("Not Long Ago", [.spaceGrey, .gold, .roseGold]),
        ("iBook", [.iBookTangerine, .iBookBlueberry, .iBookGraphite, .iBookIndigo, .iBookKeyLime]),
        ("Classics", [.powerBookDuo, .powerBookG3, .powerBookG4, .macBookWhite, .macBookBlack]),
    ]

    var title: String {
        switch self {
        case .silver: "Silver"
        case .spaceBlack: "Space Black"
        case .midnight: "Midnight"
        case .starlight: "Starlight"
        case .skyBlue: "Sky Blue"
        case .blush: "Blush"
        case .citrus: "Citrus"
        case .indigo, .iBookIndigo: "Indigo"
        case .spaceGrey: "Space Grey"
        case .gold: "Gold"
        case .roseGold: "Rose Gold"
        case .powerBookDuo: "PowerBook Duo"
        case .powerBookG3: "PowerBook G3"
        case .powerBookG4: "PowerBook G4"
        case .macBookWhite: "White MacBook"
        case .macBookBlack: "Black MacBook"
        case .iBookTangerine: "Tangerine"
        case .iBookBlueberry: "Blueberry"
        case .iBookGraphite: "Graphite"
        case .iBookKeyLime: "Key Lime"
        }
    }

    var isIBook: Bool {
        switch self {
        case .iBookTangerine, .iBookBlueberry, .iBookGraphite, .iBookIndigo, .iBookKeyLime: true
        default: false
        }
    }

    /// Two of them are called Indigo.
    var fullTitle: String { isIBook ? "iBook \(title)" : title }

    /// A line about the real one.
    var story: String {
        switch self {
        case .silver: "Every MacBook, Neo, Air and Pro."
        case .spaceBlack: "MacBook Pro."
        case .midnight, .starlight, .skyBlue: "MacBook Air."
        case .blush, .citrus, .indigo: "MacBook Neo."
        case .spaceGrey: "MacBook Pro, 2016 to 2023."
        case .gold: "The 12-inch MacBook, 2015."
        case .roseGold: "The 12-inch MacBook, 2016."
        case .powerBookDuo: "1992. A Duo for your Duo, with the rainbow logo. It’s upside down when open, as it was on the real one."
        case .powerBookG3: "2000. The logo is upside down when open, as it was on the real one."
        case .powerBookG4: "2001, in titanium. Apple turned the logo round, so it was the right way up when open."
        case .macBookWhite, .macBookBlack: "2006, in polycarbonate."
        case .iBookTangerine, .iBookBlueberry: "1999. The logo is upside down when open, as it was on the real one."
        case .iBookGraphite, .iBookIndigo, .iBookKeyLime: "2000. The logo is upside down when open, as it was on the real one."
        }
    }

    var logo: Logo {
        switch self {
        case .powerBookDuo: .rainbow
        case .powerBookG3: .plain(Color(white: 0.93))
        case _ where isIBook: .plain(accent)
        default: .lit
        }
    }

    /// Up to 2001 they faced whoever was about to open it, so they're upside down from behind.
    var logoIsUpsideDown: Bool { self == .powerBookDuo || self == .powerBookG3 || isIBook }

    /// As a share of the lid's height, from the top.
    var logoCentre: CGFloat {
        switch self {
        case .powerBookDuo: 0.095
        case .powerBookG3: 0.67
        case _ where isIBook: 0.55
        default: 0.5
        }
    }

    var logoHeight: CGFloat {
        switch self {
        case .powerBookDuo: 0.085
        case .powerBookG3: 0.145
        case _ where isIBook: 0.19
        default: 0.26
        }
    }

    /// An iBook's rubber and logo.
    var accent: Color {
        switch self {
        case .iBookTangerine: Color(red: 0.96, green: 0.52, blue: 0.14)
        case .iBookBlueberry: Color(red: 0.13, green: 0.66, blue: 0.78)
        case .iBookGraphite: Color(red: 0.36, green: 0.365, blue: 0.375)
        case .iBookIndigo: Color(red: 0.18, green: 0.33, blue: 0.82)
        case .iBookKeyLime: Color(red: 0.59, green: 0.88, blue: 0.16)
        default: .white
        }
    }

    /// Top, middle and bottom, from photos of the real ones. The pale ones are a little darker here, because a
    /// screen gives off light where metal only reflects it, and the logo has to outshine them.
    var metal: [Color] {
        switch self {
        case .silver: pale(0xE5E6E8, 0xD5D6D8, 0xA2A3A5)
        case .spaceBlack: exact(0x4D4B4E, 0x323033, 0x141215)
        case .midnight: exact(0x626776, 0x383E4A, 0x242B35)
        case .starlight: pale(0xE9E4DE, 0xDBD4CA, 0xAAA398)
        case .skyBlue: pale(0xDBE6EA, 0xCBD6DC, 0x9BA6AC)
        case .blush: pale(0xF1DCDB, 0xDFCAC9, 0xCAB5B4)
        case .citrus: pale(0xECE998, 0xD9D685, 0xC4C171)
        case .indigo: exact(0x6D798E, 0x4D586E, 0x404B61)
        case .spaceGrey: pale(0xB4B5BA, 0x94959A, 0x68696E)
        case .gold: pale(0xF9E6D2, 0xF0DBC4, 0xD0B798)
        case .roseGold: pale(0xFCD8D2, 0xF3C8C1, 0xD3A29B)
        case .powerBookDuo: exact(0x5B5A62, 0x4A4951, 0x3B3A42)
        case .powerBookG3: exact(0x1C1A1D, 0x252326, 0x343335)
        case .powerBookG4: exact(0xA6A6AB, 0x97979C, 0x828287)
        case .macBookWhite: exact(0xE4E5E8, 0xD3D4D8, 0xC0C1C6)
        case .macBookBlack: exact(0x2A2A2C, 0x1E1E20, 0x141415)
        case .iBookTangerine, .iBookBlueberry, .iBookGraphite, .iBookIndigo, .iBookKeyLime: exact(0xE6E8EB, 0xF1F2F4, 0xDCDEE2)
        }
    }

    var sheen: Double {
        switch self {
        case .spaceBlack, .midnight, .indigo, .powerBookG3: 0.07
        // Matt.
        case .powerBookDuo, .macBookBlack: 0.04
        // Glossy.
        case .macBookWhite: 0.45
        case _ where isIBook: 0.4
        default: 0.16
        }
    }

    private func exact(_ hexes: UInt32...) -> [Color] { hexes.map { colour($0, 1) } }
    private func pale(_ hexes: UInt32...) -> [Color] { hexes.map { colour($0, 0.86) } }
    private func colour(_ hex: UInt32, _ share: Double) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255 * share, green: Double(hex >> 8 & 0xFF) / 255 * share, blue: Double(hex & 0xFF) / 255 * share)
    }
}

// MARK: - Choosing one

struct LidPicker: View {
    @Binding var choice: Preferences.LidStyle

    var body: some View {
        ScrollView {
            LidChoices(choice: $choice).padding(20)
        }
        .navigationTitle("Lid")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct LidChoices: View {
    @Binding var choice: Preferences.LidStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(Preferences.LidStyle.groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 12) {
                    Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 12, alignment: .top)], spacing: 14) {
                        ForEach(group.styles) { swatch($0) }
                    }
                    if group.styles.contains(choice) {
                        Text(choice.story).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func swatch(_ style: Preferences.LidStyle) -> some View {
        Button { choice = style } label: {
            VStack(spacing: 6) {
                LidArt(style: style)
                    .aspectRatio(1.45, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .padding(4)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.reach, lineWidth: 2.5).opacity(choice == style ? 1 : 0)
                    }
                Text(style.title).font(.caption).multilineTextAlignment(.center).foregroundStyle(choice == style ? .primary : .secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.fullTitle)
        .accessibilityAddTraits(choice == style ? .isSelected : [])
    }
}

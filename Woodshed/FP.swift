import AppKit
import CoreText
import SwiftUI

// Futureproof Design System v2.1, translated for SwiftUI.
// Woodshed uses Tanker for display titles and a lighter accent for transport controls.

extension Color {
    init(hex: UInt32, _ alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: alpha)
    }
}

enum FP {
    // Color: core
    static let purple = Color(hex: 0xbf99ff)        // accent: focus, links, highlights, active
    static let dark = Color(hex: 0x1c1727)
    static let dark2 = Color(hex: 0x15101f)         // wells, inputs
    static let white = Color(hex: 0xffffff)
    static let ink = Color(hex: 0xece9f5)           // body text
    static let dim = Color(hex: 0xaea6be)           // muted text
    static let border = Color.white.opacity(0.15)
    static let borderSoft = Color.white.opacity(0.08)
    static let borderAccent = Color(hex: 0xa373f8, 0.24)
    static let glass = Color.white.opacity(0.05)
    // Status only, never chrome
    static let green = Color(hex: 0x70d6aa)
    static let amber = Color(hex: 0xf2c66d)
    static let red = Color(hex: 0xf28a9b)
    // Canonical stereo waveform: waveform rendering only
    static let waveL = Color(hex: 0xe879f9)
    static let waveLDeep = Color(hex: 0xc026d3)
    static let waveR = Color(hex: 0x8b5cf6)
    static let waveRDeep = Color(hex: 0x6d28d9)

    // Spacing (4px grid) and shape
    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16
    static let s5: CGFloat = 24, s6: CGFloat = 32, s7: CGFloat = 48
    static let radius: CGFloat = 14      // cards
    static let radiusSm: CGFloat = 8     // buttons, inputs, wells

    // Type: Tanker = titles only; Satoshi = everything else.
    enum Weight { case regular, medium, bold }
    static func satoshi(_ size: CGFloat, _ w: Weight = .regular) -> Font {
        let name: String
        switch w {
        case .regular: name = "SatoshiVariable-Bold_Regular"
        case .medium: name = "SatoshiVariable-Bold_Medium"
        case .bold: name = "SatoshiVariable-Bold_Bold"
        }
        return .custom(name, fixedSize: size)
    }
    static let tanker = "Tanker-Regular"

    /// The fonts ship inside the app, so nothing depends on what's installed on the Mac.
    static func registerFonts() {
        for (name, ext) in [("Tanker-Regular", "otf"), ("Satoshi-Variable", "ttf")] {
            if let url = Bundle.main.url(forResource: name, withExtension: ext) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }
}

// MARK: Typography recipes

extension View {
    func fpTitle(_ size: CGFloat = 46) -> some View { font(.custom(FP.tanker, fixedSize: size)).tracking(0.4).foregroundStyle(FP.white) }
    /// .fp-kicker: Satoshi 700, 12px, uppercase, 0.14em.
    func fpKicker(_ color: Color = FP.dim) -> some View { font(FP.satoshi(12, .bold)).tracking(1.68).textCase(.uppercase).foregroundStyle(color) }
    /// .fp-heading: Satoshi 700, 18px, white.
    func fpHeading() -> some View { font(FP.satoshi(18, .bold)).foregroundStyle(FP.white) }
    /// .fp-body: Satoshi 400, 16px, ink.
    func fpBody() -> some View { font(FP.satoshi(16)).foregroundStyle(FP.ink) }
    /// .fp-small: Satoshi 400, 14px, dim.
    func fpSmall(_ color: Color = FP.dim) -> some View { font(FP.satoshi(14)).foregroundStyle(color) }
    /// .fp-caption: Satoshi 500, 12px, dim.
    func fpCaption(_ color: Color = FP.dim) -> some View { font(FP.satoshi(12, .medium)).foregroundStyle(color) }

    func fpCard() -> some View {
        padding(.horizontal, FP.s4)
            .padding(.vertical, FP.s3)
            .background(RoundedRectangle(cornerRadius: FP.radius).fill(FP.dark))
            .overlay(RoundedRectangle(cornerRadius: FP.radius).strokeBorder(FP.borderSoft))
    }
}

// MARK: Recipe 5, buttons

struct FPButton: ButtonStyle {
    enum Kind { case primary, secondary, ghost, danger }
    enum Size { case sm, md, icon }
    var kind: Kind = .secondary
    var size: Size = .sm
    /// A selected toggle: purple text and accent border, never a filled purple block.
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        FPButtonBody(label: configuration.label, pressed: configuration.isPressed, kind: kind, size: size, active: active)
    }
}

private struct FPButtonBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let kind: FPButton.Kind
    let size: FPButton.Size
    let active: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        label
            .font(FP.satoshi(size == .md ? 15 : 13, .bold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, size == .icon ? 0 : (size == .md ? FP.s3 : 10))
            .frame(minWidth: size == .icon ? 32 : nil, minHeight: size == .md ? 40 : 30)
            .foregroundStyle(fg)
            .background(RoundedRectangle(cornerRadius: FP.radiusSm).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: FP.radiusSm).strokeBorder(stroke, lineWidth: 1))
            .brightness(kind == .primary && enabled ? (pressed ? -0.05 : hover ? 0.07 : 0) : 0)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: FP.radiusSm))
            .onHover { hover = $0 && enabled }
    }

    private var fg: Color {
        if active { return FP.purple }
        switch kind {
        case .primary: return FP.dark2
        case .secondary: return FP.ink
        case .ghost: return hover ? FP.ink : FP.dim
        case .danger: return FP.red
        }
    }
    private var bg: Color {
        if active { return FP.purple.opacity(0.14) }
        switch kind {
        case .primary: return FP.purple
        case .ghost: return hover || pressed ? FP.glass : .clear
        case .secondary, .danger:
            if pressed { return Color.white.opacity(0.04) }
            return Color.white.opacity(hover ? 0.10 : 0.06)
        }
    }
    private var stroke: Color {
        if active { return Color(hex: 0xa373f8, 0.6) }
        switch kind {
        case .primary, .ghost: return .clear
        case .secondary: return Color.white.opacity(0.10)
        case .danger: return Color(hex: 0xf28a9b, 0.35)
        }
    }
}

// MARK: Fader (6b.7): 4px dark-2 track, 14px purple thumb with a dark ring, 24px tall

struct FPFader: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    /// Draws a centre detent mark (bipolar controls).
    var detent: Double? = nil

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let frac = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = 7 + CGFloat(max(0, min(1, frac))) * (w - 14)
            ZStack(alignment: .leading) {
                Capsule().fill(FP.dark2).overlay(Capsule().strokeBorder(FP.borderSoft)).frame(height: 4)
                if let detent {
                    let d = (detent - range.lowerBound) / (range.upperBound - range.lowerBound)
                    Rectangle().fill(FP.border).frame(width: 1, height: 10).offset(x: 7 + CGFloat(d) * (w - 14) - 0.5)
                }
                Circle().fill(FP.purple)
                    .overlay(Circle().strokeBorder(Color(hex: 0x160d22), lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .offset(x: x - 7)
            }
            .frame(width: w, height: 24)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                var f = Double((v.location.x - 7) / max(1, w - 14))
                f = max(0, min(1, f))
                var nv = range.lowerBound + f * (range.upperBound - range.lowerBound)
                if let step { nv = (nv / step).rounded() * step }
                value = max(range.lowerBound, min(range.upperBound, nv))
            })
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
        }
        .frame(height: 24)
    }
}

// MARK: Recipe 12, progress: 8px track, purple fill

struct FPProgress: View {
    var value: Double?
    @State private var phase = 0.0
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.08))
                if let value {
                    Capsule().fill(FP.purple).frame(width: max(8, g.size.width * CGFloat(max(0, min(1, value)))))
                } else {
                    Capsule().fill(FP.purple.opacity(0.7)).frame(width: g.size.width * 0.3)
                        .offset(x: g.size.width * 0.7 * CGFloat(phase))
                        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { phase = 1 } }
                }
            }
        }
        .frame(height: 8)
        .clipShape(Capsule())
    }
}

// MARK: Recipe 9, input: dark-2 well, 8px radius, purple focus ring

struct FPField: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 44
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(FP.dim))
            .textFieldStyle(.plain)
            .font(FP.satoshi(14))
            .foregroundStyle(FP.ink)
            .focused($focused)
            .onSubmit(onSubmit)
            .padding(.horizontal, FP.s3)
            .frame(minHeight: height)
            .background(RoundedRectangle(cornerRadius: FP.radiusSm).fill(FP.dark2))
            .overlay(RoundedRectangle(cornerRadius: FP.radiusSm).strokeBorder(focused ? FP.purple : FP.border, lineWidth: focused ? 2 : 1))
    }
}

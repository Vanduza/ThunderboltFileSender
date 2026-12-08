import SwiftUI

enum Palette {
    static let bgTop = Color(red: 0.043, green: 0.063, blue: 0.125)      // #0B1020
    static let bgBottom = Color(red: 0.027, green: 0.035, blue: 0.078)   // #070914
    static let surface = Color(red: 0.086, green: 0.110, blue: 0.196)    // #161C32
    static let surfaceHi = Color(red: 0.118, green: 0.149, blue: 0.255)  // #1E2641
    static let stroke = Color(red: 0.227, green: 0.286, blue: 0.447)     // #3A4972
    static let bolt = Color(red: 0.220, green: 0.741, blue: 0.973)       // #38BDF8 electric cyan
    static let boltDeep = Color(red: 0.145, green: 0.388, blue: 0.922)   // #2563EB
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)      // #F59E0B
    static let success = Color(red: 0.204, green: 0.827, blue: 0.600)    // #34D399
    static let danger = Color(red: 0.973, green: 0.443, blue: 0.443)     // #F87171
    static let text = Color(red: 0.925, green: 0.945, blue: 0.988)
    static let textDim = Color(red: 0.580, green: 0.639, blue: 0.769)
    static let textFaint = Color(red: 0.400, green: 0.455, blue: 0.588)

    static let boltGradient = LinearGradient(
        colors: [bolt, boltDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let progressGradient = LinearGradient(
        colors: [bolt, boltDeep, Color(red: 0.545, green: 0.361, blue: 0.965)],
        startPoint: .leading, endPoint: .trailing)
    static let amberGradient = LinearGradient(
        colors: [amber, Color(red: 0.937, green: 0.267, blue: 0.267)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct AppBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Palette.bgTop, Palette.bgBottom],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Palette.bolt.opacity(0.14), .clear],
                           center: .init(x: 0.12, y: 0.0), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Palette.boltDeep.opacity(0.10), .clear],
                           center: .init(x: 0.95, y: 1.0), startRadius: 0, endRadius: 560)
            RadialGradient(colors: [Palette.amber.opacity(0.05), .clear],
                           center: .init(x: 0.85, y: 0.1), startRadius: 0, endRadius: 380)
        }
        .ignoresSafeArea()
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Palette.surface.opacity(0.82))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.stroke.opacity(0.45), lineWidth: 1)
            )
    }
}

struct BoltBadge: View {
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Palette.boltGradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.52, weight: .bold))
                    .foregroundStyle(.white)
            )
            .shadow(color: Palette.bolt.opacity(0.45), radius: size * 0.28, y: 2)
    }
}

struct StateChip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
            .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var enabled = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(enabled ? Palette.boltGradient
                          : LinearGradient(colors: [Palette.surfaceHi, Palette.surfaceHi],
                                           startPoint: .top, endPoint: .bottom))
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
            .shadow(color: enabled ? Palette.bolt.opacity(0.35) : .clear, radius: 8, y: 2)
    }
}

struct GhostButtonStyle: ButtonStyle {
    var tint: Color = Palette.textDim

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Palette.surfaceHi.opacity(configuration.isPressed ? 0.9 : 0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Palette.stroke.opacity(0.5), lineWidth: 1)
            )
    }
}

struct FieldStyle: ViewModifier {
    var focused = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13.5, design: .monospaced))
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.bgBottom.opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(focused ? Palette.bolt.opacity(0.8) : Palette.stroke.opacity(0.55),
                                  lineWidth: focused ? 1.5 : 1)
            )
    }
}
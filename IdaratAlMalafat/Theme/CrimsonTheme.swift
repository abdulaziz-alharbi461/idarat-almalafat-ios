import SwiftUI

/// هوية بصرية داكنة مستوحاة من قلادة أرلكينو (Arlecchino's Crimson Moon & Fatui Metallic Silver)
enum CrimsonTheme {
    // MARK: - Core Palette
    static let backgroundPrimary = Color(red: 0.035, green: 0.035, blue: 0.051)   // #09090D
    static let backgroundSecondary = Color(red: 0.071, green: 0.071, blue: 0.098) // #121219
    static let cardBackground = Color(red: 0.102, green: 0.102, blue: 0.137)      // #1A1A23
    static let elevatedSurface = Color(red: 0.141, green: 0.145, blue: 0.192)     // #242531

    static let crimsonPrimary = Color(red: 0.788, green: 0.075, blue: 0.180)      // #C9132E
    static let crimsonGlow = Color(red: 0.945, green: 0.157, blue: 0.278)         // #F12847
    static let crimsonDeep = Color(red: 0.345, green: 0.031, blue: 0.086)         // #580816

    static let metallicSilver = Color(red: 0.745, green: 0.765, blue: 0.816)      // #BEC3D0
    static let metallicMuted = Color(red: 0.514, green: 0.537, blue: 0.600)       // #838999
    static let metallicStroke = Color(red: 0.235, green: 0.247, blue: 0.310)      // #3C3F4F

    static let successGreen = Color(red: 0.180, green: 0.800, blue: 0.443)
    static let warningAmber = Color(red: 0.961, green: 0.651, blue: 0.137)

    // MARK: - Gradients
    static let crimsonGradient = LinearGradient(
        colors: [crimsonGlow, crimsonPrimary, crimsonDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let headerBannerGradient = LinearGradient(
        colors: [
            Color(red: 0.22, green: 0.03, blue: 0.07),
            Color(red: 0.08, green: 0.07, blue: 0.11),
            backgroundPrimary
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardBorderGradient = LinearGradient(
        colors: [
            crimsonPrimary.opacity(0.45),
            metallicStroke.opacity(0.65),
            Color.white.opacity(0.06)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct CrimsonCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var highlightCrimson: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(CrimsonTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(
                        highlightCrimson
                            ? AnyShapeStyle(CrimsonTheme.crimsonGradient)
                            : AnyShapeStyle(CrimsonTheme.cardBorderGradient),
                        lineWidth: highlightCrimson ? 1.4 : 1.0
                    )
            )
            .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 5)
    }
}

struct CrimsonPrimaryButtonStyle: ButtonStyle {
    var isCompact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: isCompact ? 14 : 16, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, isCompact ? 14 : 20)
            .padding(.vertical, isCompact ? 10 : 14)
            .background(
                RoundedRectangle(cornerRadius: isCompact ? 12 : 14, style: .continuous)
                    .fill(CrimsonTheme.crimsonGradient)
            )
            .overlay(
                RoundedRectangle(cornerRadius: isCompact ? 12 : 14, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
            )
            .shadow(
                color: CrimsonTheme.crimsonPrimary.opacity(configuration.isPressed ? 0.2 : 0.45),
                radius: configuration.isPressed ? 4 : 10,
                x: 0,
                y: 4
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    func crimsonCard(cornerRadius: CGFloat = 18, highlight: Bool = false) -> some View {
        modifier(CrimsonCardModifier(cornerRadius: cornerRadius, highlightCrimson: highlight))
    }
}

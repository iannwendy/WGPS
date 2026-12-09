import SwiftUI

/// Mirrage-inspired dark glass visual tokens for WGPS.
enum WGPSTheme {
    // MARK: - Core Palette
    /// Deep obsidian backdrop (`#050706`).
    static let background = Color(red: 5.0 / 255.0, green: 7.0 / 255.0, blue: 6.0 / 255.0)
    /// Translucent dark glass surface (`#090D0CE6`).
    static let surface = Color(red: 9.0 / 255.0, green: 13.0 / 255.0, blue: 12.0 / 255.0).opacity(0.90)
    /// Subtle control pill surface fill.
    static let controlFill = Color.white.opacity(0.08)

    /// Primary Mint (`#4DFFB0`) — active spoofing, cruising, primary CTAs.
    static let mint = Color(red: 77.0 / 255.0, green: 255.0 / 255.0, blue: 176.0 / 255.0)
    /// High-contrast dark ink on Mint fills (`#04231A`).
    static let mintInk = Color(red: 4.0 / 255.0, green: 35.0 / 255.0, blue: 26.0 / 255.0)
    /// Amber (`#FFCE54`) — slowing for curves/junctions, warnings, reconnecting.
    static let amber = Color(red: 255.0 / 255.0, green: 206.0 / 255.0, blue: 84.0 / 255.0)
    /// Rose (`#FF6B6B`) — red light stops, Stop button, errors/dropped state.
    static let rose = Color(red: 255.0 / 255.0, green: 107.0 / 255.0, blue: 107.0 / 255.0)

    // MARK: - Semantic Tokens
    static let accent = mint
    static let accentInk = mintInk
    static let accentSecondary = amber
    static let danger = rose

    static let statusGood = mint
    static let statusWarn = amber
    static let statusBad = rose
    static let statusMuted = Color.white.opacity(0.55)

    static let panelStroke = Color.white.opacity(0.12)

    // MARK: - Map & Route Styling
    static let routeTraveled = mint
    static let routeRemaining = mint.opacity(0.22)
    static let junctionUpcoming = amber
    static let junctionStopped = rose
    static let junctionPassed = Color.white.opacity(0.28)
}

enum WGPSGlassStyle {
    case regular
    case clear
    case interactive
}

/// Liquid Glass on iOS 26+ (Xcode 26 / Swift 6.2+ SDK); dark glass fallback on earlier SDKs/OS.
struct WGPSGlassModifier<S: Shape>: ViewModifier {
    var style: WGPSGlassStyle
    var shape: S
    var tint: Color?

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content
                .glassEffect(glass, in: shape)
                // Glass draws outside layout bounds; expand hit-testing to match.
                .contentShape(shape)
        } else {
            fallbackChrome(for: content)
        }
        #else
        fallbackChrome(for: content)
        #endif
    }

    @ViewBuilder
    private func fallbackChrome(for content: Content) -> some View {
        content
            .background {
                shape.fill(.ultraThinMaterial)
                shape.fill(WGPSTheme.surface.opacity(style == .clear ? 0.65 : 0.88))
                if let tint {
                    shape.fill(tint.opacity(0.35))
                }
            }
            .overlay(shape.stroke(WGPSTheme.panelStroke, lineWidth: 1))
            .contentShape(shape)
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var glass: Glass {
        var g: Glass = style == .clear ? .clear : .regular
        if style == .interactive { g = g.interactive() }
        if let tint { g = g.tint(tint) }
        return g
    }
    #endif
}

extension View {
    func wgpsGlass<S: Shape>(
        _ style: WGPSGlassStyle = .regular,
        tint: Color? = nil,
        in shape: S
    ) -> some View {
        modifier(WGPSGlassModifier(style: style, shape: shape, tint: tint))
    }

    func wgpsGlass(_ style: WGPSGlassStyle = .regular, tint: Color? = nil) -> some View {
        wgpsGlass(style, tint: tint, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

// MARK: - Wave 2A Compatibility Shims
// Preserved so untouched Feature views compile before @ui-ux migrates them to WGPSTheme / wgpsGlass.
typealias LocusTheme = WGPSTheme
typealias LocusGlassStyle = WGPSGlassStyle

extension View {
    func locusGlass<S: Shape>(
        _ style: WGPSGlassStyle = .regular,
        tint: Color? = nil,
        in shape: S
    ) -> some View {
        wgpsGlass(style, tint: tint, in: shape)
    }

    func locusGlass(_ style: WGPSGlassStyle = .regular, tint: Color? = nil) -> some View {
        wgpsGlass(style, tint: tint)
    }
}

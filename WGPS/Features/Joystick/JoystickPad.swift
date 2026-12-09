import SwiftUI
import UIKit
import WGPSCore

/// Floating dark-glass live movement thumbstick with integrated Walk / Jog / Cycle / Drive mode selector.
struct JoystickPad: View {
    @EnvironmentObject private var session: SpoofSession
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    @State private var dragOffset: CGSize = .zero
    @State private var isEngaged = false
    @State private var hitEdgeHaptic = false

    private let trackRadius: CGFloat = 52
    private let knobSize: CGFloat = 44

    var body: some View {
        let _ = appLanguageRaw
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(TravelMode.allCases) { mode in
                    let selected = session.travelMode == mode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        session.switchTravelMode(mode)
                    } label: {
                        Image(systemName: mode.sfSymbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(selected ? WGPSTheme.mintInk : .primary)
                            .frame(width: 30, height: 28)
                            .background(
                                Capsule().fill(selected ? WGPSTheme.mint : WGPSTheme.controlFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.localizedName)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    session.stopJoystick()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(WGPSTheme.controlFill))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("joystick.close_a11y"))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .wgpsGlass(.regular, in: Capsule())

            ZStack {
                Circle()
                    .frame(width: trackRadius * 2 + 30, height: trackRadius * 2 + 30)
                    .wgpsGlass(.regular, in: Circle())

                // Subtle compass ticks
                Group {
                    Text("N")
                        .offset(y: -(trackRadius + 2))
                    Text("S")
                        .offset(y: trackRadius + 2)
                    Text("W")
                        .offset(x: -(trackRadius + 2))
                    Text("E")
                        .offset(x: trackRadius + 2)
                }
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .foregroundStyle(WGPSTheme.statusMuted)

                Circle()
                    .stroke(WGPSTheme.mint.opacity(isEngaged ? 0.55 : 0.28), lineWidth: 1.5)
                    .frame(width: trackRadius * 2 - 12, height: trackRadius * 2 - 12)

                Circle()
                    .fill(WGPSTheme.mint.opacity(0.12))
                    .frame(width: 14, height: 14)

                Circle()
                    .fill(WGPSTheme.mint)
                    .frame(width: knobSize, height: knobSize)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.4), lineWidth: 1.5)
                    )
                    .shadow(color: WGPSTheme.mint.opacity(isEngaged ? 0.65 : 0.35), radius: isEngaged ? 12 : 6)
                    .scaleEffect(isEngaged ? 1.06 : 1.0)
                    .offset(dragOffset)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                if !isEngaged {
                                    isEngaged = true
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                }
                                let (limited, clamped) = clamp(value.translation, radius: trackRadius)
                                if clamped && !hitEdgeHaptic {
                                    hitEdgeHaptic = true
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6)
                                } else if !clamped {
                                    hitEdgeHaptic = false
                                }
                                dragOffset = limited
                                let dx = Double(limited.width / trackRadius)
                                // Upward drag (negative screen Y) maps to geographic North (+dy).
                                let dy = Double(-limited.height / trackRadius)
                                session.updateJoystick(dx: dx, dy: dy)
                            }
                            .onEnded { _ in
                                isEngaged = false
                                hitEdgeHaptic = false
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                                    dragOffset = .zero
                                }
                                session.updateJoystick(dx: 0, dy: 0)
                            }
                    )
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.tr("joystick.a11y_label", session.travelMode.localizedName))
        }
    }

    private func clamp(_ translation: CGSize, radius: CGFloat) -> (CGSize, Bool) {
        let length = hypot(translation.width, translation.height)
        guard length > radius else { return (translation, false) }
        let scale = radius / length
        return (CGSize(width: translation.width * scale, height: translation.height * scale), true)
    }
}

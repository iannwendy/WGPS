import SwiftUI
import UIKit
import WGPSCore

/// Live Mirrage-inspired dark-glass simulation HUD shown at the bottom whenever a route is active.
struct SimulationHUDView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    @Binding var isFollowing3D: Bool
    var onToggleFollow3D: (() -> Void)?

    @State private var pulseRedLight = false

    private let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    var body: some View {
        let _ = appLanguageRaw
        if let snapshot = session.routeSnapshot {
            let useImperial = session.realism.useImperialUnits

            VStack(spacing: 12) {
                // MARK: Optional Subtle Destination Header
                if let destination = resolvedDestinationName {
                    HStack(spacing: 6) {
                        Image(systemName: "flag.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WGPSTheme.rose)
                        Text(destination)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(Int((snapshot.progress * 100).rounded()))%")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(WGPSTheme.statusMuted)
                    }
                }

                // MARK: Phase Status Row
                phaseRow(snapshot: snapshot)

                // MARK: 4-Column Monospaced Telemetry (Speed, Remaining, ETA, Arrival Clock)
                HStack(spacing: 0) {
                    telemetryCell(
                        value: SpeedUnits.formatSpeedNumber(snapshot.speedMPS, imperial: useImperial),
                        label: SpeedUnits.speedUnitLabel(imperial: useImperial),
                        valueColor: WGPSTheme.mint,
                        large: true
                    )

                    dividerBar

                    telemetryCell(
                        value: L10n.formatDistance(snapshot.remainingDistance, imperial: useImperial),
                        label: L10n.tr("hud.remaining"),
                        valueColor: .primary,
                        large: false
                    )

                    dividerBar

                    telemetryCell(
                        value: L10n.formatETA(snapshot.etaSeconds),
                        label: L10n.tr("hud.eta"),
                        valueColor: .primary,
                        large: false
                    )

                    dividerBar

                    telemetryCell(
                        value: arrivalClockText(for: snapshot),
                        label: snapshot.phase == .arrived ? L10n.tr("common.done") : L10n.tr("hud.arrival"),
                        valueColor: snapshot.phase == .arrived ? WGPSTheme.mint : .primary,
                        large: false
                    )
                }

                // MARK: Linear Progress Bar
                GeometryReader { geo in
                    let clamped = min(1.0, max(0.0, snapshot.progress))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(WGPSTheme.mint)
                            .frame(width: max(6, geo.size.width * clamped))
                    }
                }
                .frame(height: 4)
                .animation(.linear(duration: 0.22), value: snapshot.progress)

                // MARK: Inline 4-Mode Switcher
                HStack(spacing: 6) {
                    ForEach(TravelMode.allCases) { mode in
                        let selected = session.travelMode == mode
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            session.switchTravelMode(mode)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: mode.sfSymbol)
                                    .font(.caption.weight(.semibold))
                                Text(mode.localizedName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(selected ? WGPSTheme.mintInk : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(selected ? WGPSTheme.mint : WGPSTheme.controlFill)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // MARK: Transport Controls
                HStack(spacing: 10) {
                    if snapshot.phase == .arrived {
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            if let route = session.activeRoute {
                                session.startRoute(
                                    route,
                                    mode: session.travelMode,
                                    destinationName: session.routeDestinationName,
                                    pairingPath: pairing.pairingPath
                                )
                                isFollowing3D = true
                                onToggleFollow3D?()
                            }
                        } label: {
                            Label(L10n.tr("hud.replay"), systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(WGPSTheme.mintInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(WGPSTheme.mint))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if session.isRoutePaused {
                                session.resumeRoute()
                            } else {
                                session.pauseRoute()
                            }
                        } label: {
                            Label(
                                session.isRoutePaused ? L10n.tr("hud.resume") : L10n.tr("hud.pause"),
                                systemImage: session.isRoutePaused ? "play.fill" : "pause.fill"
                            )
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(session.isRoutePaused ? WGPSTheme.mintInk : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                Capsule().fill(session.isRoutePaused ? WGPSTheme.mint : WGPSTheme.controlFill)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        isFollowing3D.toggle()
                        onToggleFollow3D?()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isFollowing3D ? "location.north.line.fill" : "location.north.line")
                            Text(L10n.tr("common.3d"))
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isFollowing3D ? WGPSTheme.mintInk : .primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(
                            Capsule().fill(isFollowing3D ? WGPSTheme.mint : WGPSTheme.controlFill)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFollowing3D ? L10n.tr("hud.disable_3d_a11y") : L10n.tr("hud.enable_3d_a11y"))

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isFollowing3D = false
                        session.stop()
                    } label: {
                        Text(L10n.tr("common.stop"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.rose))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .wgpsGlass(.regular, in: cardShape)
            .contentShape(cardShape)
            .onChange(of: snapshot.phase.isStoppedAtLight) { _, stopped in
                if stopped {
                    withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                        pulseRedLight = true
                    }
                } else {
                    pulseRedLight = false
                }
            }
        }
    }

    @ViewBuilder
    private func phaseRow(snapshot: RouteSnapshot) -> some View {
        let style = phaseStyle(snapshot.phase)

        HStack(spacing: 8) {
            Circle()
                .fill(style.color)
                .frame(width: 8, height: 8)
                .shadow(color: style.color.opacity(0.75), radius: snapshot.phase.isStoppedAtLight && pulseRedLight ? 7 : 3)
                .scaleEffect(snapshot.phase.isStoppedAtLight && pulseRedLight ? 1.25 : 1.0)

            Text(style.label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(snapshot.phase.isStoppedAtLight ? WGPSTheme.rose : .primary)
                .monospacedDigit()
                .lineLimit(1)

            Spacer(minLength: 8)

            if case .stoppedAtLight = snapshot.phase {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    session.skipJunctionWait()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "forward.fill")
                            .font(.caption2)
                        Text(L10n.tr("common.skip"))
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(WGPSTheme.mintInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(WGPSTheme.mint))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            } else if session.realism.loopRoute {
                Label(L10n.tr("common.loop"), systemImage: "repeat")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WGPSTheme.mint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(WGPSTheme.mint.opacity(0.14), in: Capsule())
            } else if resolvedDestinationName == nil {
                Text("\(Int((snapshot.progress * 100).rounded()))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(WGPSTheme.statusMuted)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: snapshot.phase)
    }

    private var resolvedDestinationName: String? {
        guard let raw = session.routeDestinationName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private func arrivalClockText(for snapshot: RouteSnapshot) -> String {
        if snapshot.phase == .arrived {
            return L10n.formatClockTime(Date())
        }
        return L10n.formatArrivalTime(etaSeconds: snapshot.etaSeconds)
    }

    private func phaseStyle(_ phase: SimulationPhase) -> (color: Color, label: String) {
        let color: Color
        switch phase {
        case .cruising, .arrived:
            color = WGPSTheme.mint
        case .slowingForTurn, .slowingForJunction:
            color = WGPSTheme.amber
        case .stoppedAtLight:
            color = WGPSTheme.rose
        case .paused:
            color = WGPSTheme.statusMuted
        }
        return (color, phase.localizedLabel)
    }

    private func telemetryCell(value: String, label: String, valueColor: Color, large: Bool) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(large ? .title2.weight(.bold).monospacedDigit() : .headline.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(label)
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(WGPSTheme.statusMuted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var dividerBar: some View {
        Rectangle()
            .fill(WGPSTheme.panelStroke)
            .frame(width: 1, height: 28)
    }
}

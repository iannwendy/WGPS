import SwiftUI
import UIKit
import WGPSCore

/// Google Maps-style live turn-by-turn navigation banner pinned to the top of `MapHomeView`
/// whenever a road-snapped route is actively simulating.
struct TurnByTurnBannerView: View {
    @EnvironmentObject private var session: SpoofSession
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    var onOpenSteps: () -> Void

    private let primaryShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private let thenShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        let _ = appLanguageRaw
        let snapshot = session.routeSnapshot
        let useImperial = session.realism.useImperialUnits
        let isStoppedAtLight = snapshot?.phase.isStoppedAtLight ?? false
        let isArrived = snapshot?.phase == .arrived

        VStack(alignment: .leading, spacing: 6) {
            if let nav = session.activeNavigation {
                let showArrivedState = isArrived || (nav.currentStep.maneuver == .arrive && nav.distanceToManeuver < 4.0)
                let accentColor: Color = isStoppedAtLight ? WGPSTheme.rose : WGPSTheme.mint
                let symbolName: String = showArrivedState ? "flag.checkered" : nav.currentStep.maneuver.sfSymbol

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onOpenSteps()
                } label: {
                    HStack(spacing: 12) {
                        // Prominent Maneuver Icon
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(accentColor.opacity(0.16))
                                .frame(width: 52, height: 52)

                            Image(systemName: symbolName)
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(accentColor)
                                .symbolRenderingMode(.hierarchical)
                        }

                        // Live Countdown Distance + Clear 2-Line Instruction
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(showArrivedState
                                     ? L10n.tr("nav.arrived")
                                     : L10n.formatDistance(nav.distanceToManeuver, imperial: useImperial))
                                    .font(.title2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(showArrivedState ? WGPSTheme.mint : .primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)

                                if isStoppedAtLight, case .stoppedAtLight(_, let remaining) = snapshot?.phase {
                                    let secs = remaining.isFinite ? max(0, Int(ceil(remaining))) : 0
                                    Text(L10n.tr("nav.red_light_seconds", secs))
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Capsule().fill(WGPSTheme.rose))
                                }
                            }

                            Text(resolvedInstruction(for: nav.currentStep, isArrived: showArrivedState))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary.opacity(0.92))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        // Compact Directions List Button Visual
                        Image(systemName: "list.bullet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(WGPSTheme.controlFill))
                            .overlay(Circle().stroke(WGPSTheme.panelStroke, lineWidth: 1))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .wgpsGlass(.regular, in: primaryShape)
                    .overlay(primaryShape.stroke(accentColor.opacity(0.42), lineWidth: 1.25))
                    .shadow(color: .black.opacity(0.32), radius: 12, y: 5)
                    .contentShape(primaryShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("nav.banner_a11y", resolvedInstruction(for: nav.currentStep, isArrived: showArrivedState)))

                // Attached Secondary "Then" Sub-Pill
                if !showArrivedState, let next = nav.nextStep {
                    HStack(spacing: 7) {
                        Text(L10n.tr("common.then"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WGPSTheme.statusMuted)

                        Image(systemName: next.maneuver.sfSymbol)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(WGPSTheme.mint)

                        Text(next.localizedInstruction.isEmpty ? (next.streetName ?? L10n.tr("common.continue")) : next.localizedInstruction)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .wgpsGlass(.regular, in: thenShape)
                    .overlay(thenShape.stroke(WGPSTheme.panelStroke, lineWidth: 1))
                    .shadow(color: .black.opacity(0.24), radius: 6, y: 2)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            } else if let snapshot {
                // Graceful fallback if a custom route has no navigation steps
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onOpenSteps()
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill((isStoppedAtLight ? WGPSTheme.rose : WGPSTheme.mint).opacity(0.16))
                                .frame(width: 48, height: 48)
                            Image(systemName: isArrived ? "flag.checkered" : "location.north.fill")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(isStoppedAtLight ? WGPSTheme.rose : WGPSTheme.mint)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(isArrived
                                 ? L10n.tr("nav.arrived")
                                 : L10n.formatDistance(snapshot.remainingDistance, imperial: useImperial))
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(.primary)
                            Text(fallbackTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "list.bullet")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(WGPSTheme.controlFill))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .wgpsGlass(.regular, in: primaryShape)
                    .overlay(primaryShape.stroke(WGPSTheme.mint.opacity(0.35), lineWidth: 1.2))
                    .contentShape(primaryShape)
                }
                .buttonStyle(.plain)
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: session.activeNavigation?.currentStepIndex)
    }

    private var fallbackTitle: String {
        if let dest = session.routeDestinationName?.trimmingCharacters(in: .whitespacesAndNewlines), !dest.isEmpty {
            return dest
        }
        if let name = session.activeRoute?.name.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return L10n.tr("nav.following_route")
    }

    private func resolvedInstruction(for step: NavigationStep, isArrived: Bool) -> String {
        let localized = step.localizedInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        if isArrived {
            if let dest = session.routeDestinationName?.trimmingCharacters(in: .whitespacesAndNewlines), !dest.isEmpty {
                return dest
            }
            return localized.isEmpty ? L10n.tr("nav.destination_reached") : localized
        }
        if !localized.isEmpty {
            return localized
        }
        if let street = step.streetName?.trimmingCharacters(in: .whitespacesAndNewlines), !street.isEmpty {
            return street
        }
        return fallbackTitle
    }
}

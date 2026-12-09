import SwiftUI
import WGPSCore

/// Full dark-glass turn-by-turn directions sheet showing completed, active, and upcoming maneuvers.
struct StepsListSheet: View {
    let steps: [NavigationStep]
    let currentStepIndex: Int?
    let distanceToCurrentManeuver: Double?
    let destinationName: String?
    let routeName: String
    let totalDistance: Double
    let remainingDistance: Double?
    let etaSeconds: Double?
    let useImperial: Bool

    @Environment(\.dismiss) private var dismiss
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    private var headerTitle: String {
        if let dest = destinationName?.trimmingCharacters(in: .whitespacesAndNewlines), !dest.isEmpty {
            return dest
        }
        let trimmedRoute = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedRoute.isEmpty ? L10n.tr("nav.route_directions") : trimmedRoute
    }

    private var arrivalClockString: String? {
        guard let eta = etaSeconds, eta.isFinite, eta >= 0 else { return nil }
        return L10n.formatArrivalTime(etaSeconds: eta)
    }

    var body: some View {
        let _ = appLanguageRaw
        NavigationStack {
            Group {
                if steps.isEmpty {
                    emptyState
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 12) {
                                summaryCard

                                LazyVStack(spacing: 8) {
                                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                                        stepRow(step, index: index)
                                            .id(index)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 28)
                        }
                        .onAppear {
                            if let activeIndex = currentStepIndex, steps.indices.contains(activeIndex) {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(activeIndex, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .background(WGPSTheme.background.ignoresSafeArea())
            .navigationTitle(L10n.tr("nav.directions_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("common.done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(WGPSTheme.mint)
                }
            }
        }
    }

    // MARK: - Summary Header

    private var summaryCard: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "flag.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(WGPSTheme.rose)
                Text(headerTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(steps.count == 1 ? L10n.tr("nav.step_one", steps.count) : L10n.tr("nav.step_many", steps.count))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(WGPSTheme.mint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(WGPSTheme.mint.opacity(0.14), in: Capsule())
            }

            HStack(spacing: 14) {
                Label(
                    L10n.formatDistance(remainingDistance ?? totalDistance, imperial: useImperial),
                    systemImage: "road.lanes"
                )
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)

                if let eta = etaSeconds, eta.isFinite {
                    Label(L10n.formatETA(eta), systemImage: "clock")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let clock = arrivalClockString {
                    Text(L10n.tr("nav.arrive_at", clock))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(WGPSTheme.mint)
                }
            }
        }
        .padding(14)
        .wgpsGlass(.regular, in: shape)
    }

    // MARK: - Step Row

    private func stepRow(_ step: NavigationStep, index: Int) -> some View {
        let isCompleted = currentStepIndex.map { index < $0 } ?? false
        let isCurrent = currentStepIndex == index
        let isArrive = step.maneuver == .arrive
        let rowShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(iconBackdrop(isCurrent: isCurrent, isCompleted: isCompleted, isArrive: isArrive))
                    .frame(width: 38, height: 38)

                Image(systemName: isCompleted ? "checkmark" : step.maneuver.sfSymbol)
                    .font(.system(size: isCompleted ? 14 : 17, weight: .bold))
                    .foregroundStyle(iconForeground(isCurrent: isCurrent, isCompleted: isCompleted, isArrive: isArrive))
            }

            VStack(alignment: .leading, spacing: 3) {
                let localizedText = step.localizedInstruction
                Text(localizedText.isEmpty ? (step.streetName ?? L10n.tr("common.continue")) : localizedText)
                    .font(.subheadline.weight(isCurrent ? .bold : .medium))
                    .foregroundStyle(isCompleted ? .secondary : .primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    if isCurrent, let countdown = distanceToCurrentManeuver {
                        if isArrive && countdown < 4.0 {
                            Text(L10n.tr("nav.arrived"))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(WGPSTheme.mint)
                        } else {
                            Text(countdown < 5.0
                                 ? L10n.tr("common.now")
                                 : L10n.tr("nav.in_distance", L10n.formatDistance(countdown, imperial: useImperial)))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(WGPSTheme.mint)
                        }
                    } else if isArrive {
                        Text(L10n.tr("chooser.destination_label"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isCompleted ? .secondary : WGPSTheme.mint)
                    } else if step.stepDistance > 0 {
                        Text(L10n.formatDistance(step.stepDistance, imperial: useImperial))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    if let street = step.streetName,
                       !street.isEmpty,
                       !localizedText.localizedCaseInsensitiveContains(street) {
                        Text("· \(street)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isCurrent {
                let arrivedNow = isArrive && (distanceToCurrentManeuver ?? 0) < 4.0
                Text(arrivedNow ? L10n.tr("nav.arrived") : L10n.tr("common.next"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(WGPSTheme.mintInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(WGPSTheme.mint))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background {
            if isCurrent {
                rowShape.fill(WGPSTheme.mint.opacity(0.13))
            } else {
                rowShape.fill(WGPSTheme.controlFill.opacity(isCompleted ? 0.5 : 0.9))
            }
        }
        .overlay(
            rowShape.stroke(
                isCurrent ? WGPSTheme.mint.opacity(0.55) : WGPSTheme.panelStroke.opacity(isCompleted ? 0.45 : 0.8),
                lineWidth: isCurrent ? 1.25 : 0.8
            )
        )
        .opacity(isCompleted ? 0.48 : 1.0)
    }

    private func iconBackdrop(isCurrent: Bool, isCompleted: Bool, isArrive: Bool) -> Color {
        if isCurrent {
            return WGPSTheme.mint
        }
        if isCompleted {
            return Color.white.opacity(0.08)
        }
        if isArrive {
            return WGPSTheme.rose.opacity(0.18)
        }
        return WGPSTheme.mint.opacity(0.14)
    }

    private func iconForeground(isCurrent: Bool, isCompleted: Bool, isArrive: Bool) -> Color {
        if isCurrent {
            return WGPSTheme.mintInk
        }
        if isCompleted {
            return WGPSTheme.statusMuted
        }
        if isArrive {
            return WGPSTheme.rose
        }
        return WGPSTheme.mint
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.turn.up.right.diamond")
                .font(.largeTitle)
                .foregroundStyle(WGPSTheme.mint.opacity(0.8))
            Text(L10n.tr("nav.no_steps_title"))
                .font(.headline)
            Text(L10n.tr("nav.no_steps_detail"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

import CoreLocation
import SwiftUI
import UIKit
import WGPSCore

/// Shared duration estimation helper so floating map ETA pills, Route Proposal Cards,
/// and the live simulation HUD always agree across Drive / Cycle / Walk / Jog and speed overrides.
enum RouteChooserEstimate {
    static func effectiveCruiseMPS(
        for option: RouteOption?,
        mode: TravelMode,
        speedOverrideMPS: Double?
    ) -> Double {
        if let override = speedOverrideMPS, override.isFinite, override > 0 {
            let range = mode.speedRangeMPS
            return min(range.upperBound, max(range.lowerBound, override))
        }
        if mode == .drive, let option {
            return option.route.suggestedDriveSpeedMPS
        }
        return mode.defaultSpeedMPS
    }

    static func durationSeconds(
        for option: RouteOption,
        mode: TravelMode,
        speedOverrideMPS: Double?
    ) -> TimeInterval {
        guard option.totalDistance > 0 else { return 0 }
        if let override = speedOverrideMPS, override.isFinite, override > 0 {
            let range = mode.speedRangeMPS
            let clamped = min(range.upperBound, max(range.lowerBound, override))
            return option.totalDistance / max(0.5, clamped)
        }
        if mode == .drive, option.expectedTravelTime.isFinite, option.expectedTravelTime > 0 {
            return option.expectedTravelTime
        }
        let cruise = effectiveCruiseMPS(for: option, mode: mode, speedOverrideMPS: nil)
        return option.totalDistance / max(0.5, cruise)
    }
}

/// Compact Google Maps-style top Start / Destination picker card shown at the top of `MapHomeView`
/// during Route Preview / Chooser Mode.
struct RouteChooserTopCard: View {
    let startName: String?
    let destinationName: String?
    var onTapStart: () -> Void
    var onTapDestination: () -> Void

    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    private let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        let _ = appLanguageRaw
        HStack(spacing: 11) {
            // Vertical Start → Destination route line indicator
            VStack(spacing: 3) {
                Circle()
                    .fill(WGPSTheme.mint)
                    .frame(width: 9, height: 9)
                    .shadow(color: WGPSTheme.mint.opacity(0.6), radius: 3)

                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(Color.white.opacity(0.32))
                        .frame(width: 2.5, height: 2.5)
                }

                Circle()
                    .fill(WGPSTheme.rose)
                    .frame(width: 9, height: 9)
                    .shadow(color: WGPSTheme.rose.opacity(0.6), radius: 3)
            }
            .padding(.vertical, 6)

            // Tappable Start & Destination fields
            VStack(spacing: 0) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onTapStart()
                } label: {
                    HStack(spacing: 6) {
                        Text(displayLabel(startName, placeholder: L10n.tr("chooser.choose_start")))
                            .font(.subheadline.weight(hasText(startName) ? .semibold : .regular))
                            .foregroundStyle(hasText(startName) ? .primary : .secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "magnifyingglass")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("chooser.start_a11y", startName ?? L10n.tr("common.not_selected")))

                Divider()
                    .overlay(WGPSTheme.panelStroke)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onTapDestination()
                } label: {
                    HStack(spacing: 6) {
                        Text(displayLabel(destinationName, placeholder: L10n.tr("chooser.choose_destination")))
                            .font(.subheadline.weight(hasText(destinationName) ? .semibold : .regular))
                            .foregroundStyle(hasText(destinationName) ? .primary : WGPSTheme.mint)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: "mappin.and.ellipse")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(WGPSTheme.rose)
                    }
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("chooser.destination_a11y", destinationName ?? L10n.tr("common.not_selected")))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .wgpsGlass(.regular, in: cardShape)
        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
    }

    private func hasText(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func displayLabel(_ value: String?, placeholder: String) -> String {
        guard let value else { return placeholder }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? placeholder : trimmed
    }
}

/// Compact Google Maps-style live route chooser overlay anchored at the bottom of `MapHomeView`.
struct RouteChooserOverlayView: View {
    let startName: String?
    let destinationName: String?
    let canSaveRoute: Bool
    let options: [RouteOption]
    let selectedOptionID: UUID?
    let isLoading: Bool
    let errorMessage: String?
    let useImperial: Bool

    @Binding var selectedMode: TravelMode
    @Binding var trafficStopsEnabled: Bool
    @Binding var speedOverrideMPS: Double?
    let savedBannerVisible: Bool

    var onSelectMode: (TravelMode) -> Void
    var onSelectOption: (RouteOption) -> Void
    var onSwapEndpoints: () -> Void
    var onOpenMultiStopPlanner: () -> Void
    var onSaveRoute: () -> Void
    var onRetry: () -> Void
    var onStartNavigation: (RouteOption) -> Void
    var onClose: () -> Void

    @State private var showSpeedSlider = false
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    private let cardShape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    private var selectedOption: RouteOption? {
        guard let selectedOptionID else { return options.first }
        return options.first(where: { $0.id == selectedOptionID }) ?? options.first
    }

    private var effectiveCruiseMPS: Double {
        RouteChooserEstimate.effectiveCruiseMPS(
            for: selectedOption,
            mode: selectedMode,
            speedOverrideMPS: speedOverrideMPS
        )
    }

    private var canStartNavigation: Bool {
        !isLoading && errorMessage == nil && selectedOption != nil
    }

    private var compactEndpointsSummary: String {
        let start = shortEndpointLabel(startName, fallback: L10n.tr("chooser.start_label"))
        let dest = shortEndpointLabel(destinationName, fallback: L10n.tr("chooser.destination_label"))
        return "\(start) → \(dest)"
    }

    var body: some View {
        let _ = appLanguageRaw
        VStack(spacing: 11) {
            headerRow

            modeSwitcherRow

            routeProposalsSection

            realismQuickRow

            if showSpeedSlider {
                inlineSpeedSlider
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            startNavigationButton
        }
        .padding(14)
        .wgpsGlass(.regular, in: cardShape)
        .contentShape(cardShape)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: showSpeedSlider)
        .animation(.easeInOut(duration: 0.22), value: isLoading)
    }

    // MARK: - Header Row (Start → Destination pill + Swap + Multi-Stop/GPX + Close)

    private var headerRow: some View {
        HStack(spacing: 7) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(WGPSTheme.mint)
                } else {
                    Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(WGPSTheme.mint)
                }

                Text(compactEndpointsSummary)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Capsule().fill(WGPSTheme.controlFill))

            let canSwap = hasEndpointText(startName) || hasEndpointText(destinationName)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSwapEndpoints()
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(WGPSTheme.mint)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(WGPSTheme.mint.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSwap)
            .opacity(canSwap ? 1.0 : 0.45)
            .accessibilityLabel(L10n.tr("chooser.swap_a11y"))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenMultiStopPlanner()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.caption2.weight(.bold))
                    Text(L10n.tr("chooser.stops_gpx"))
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Capsule().fill(WGPSTheme.controlFill))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("chooser.stops_gpx_a11y"))

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(WGPSTheme.controlFill))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("chooser.close_a11y"))
        }
    }

    // MARK: - Inline 4-Mode Switcher

    private var modeSwitcherRow: some View {
        HStack(spacing: 6) {
            ForEach(TravelMode.allCases) { mode in
                let isSelected = selectedMode == mode
                Button {
                    guard selectedMode != mode else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSelectMode(mode)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.sfSymbol)
                            .font(.caption.weight(.semibold))
                        Text(mode.localizedName)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(isSelected ? WGPSTheme.mintInk : .primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(isSelected ? WGPSTheme.mint : WGPSTheme.controlFill)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Route Proposals / Loading / Error / Empty

    @ViewBuilder
    private var routeProposalsSection: some View {
        if isLoading {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(WGPSTheme.mint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("chooser.loading_title"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(selectedMode.prefersAutomobileRouting ? L10n.tr("chooser.loading_roads") : L10n.tr("chooser.loading_walkways"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WGPSTheme.controlFill)
            )
        } else if let errorMessage {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(WGPSTheme.rose)
                        .padding(.top, 1)

                    Text(errorMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onRetry()
                } label: {
                    Label(L10n.tr("chooser.retry_route"), systemImage: "arrow.clockwise")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(WGPSTheme.mintInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(WGPSTheme.mint))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WGPSTheme.rose.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(WGPSTheme.rose.opacity(0.42), lineWidth: 1)
            )
        } else if options.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "map")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WGPSTheme.mint)
                Text(L10n.tr("chooser.empty_hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WGPSTheme.controlFill)
            )
        } else if options.count == 1, let onlyOption = options.first {
            routeOptionCard(onlyOption, isSelected: true, fixedWidth: nil)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(options) { option in
                        let isSelected = option.id == selectedOption?.id
                        routeOptionCard(option, isSelected: isSelected, fixedWidth: 204)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func routeOptionCard(_ option: RouteOption, isSelected: Bool, fixedWidth: CGFloat?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let etaSec = RouteChooserEstimate.durationSeconds(
            for: option,
            mode: selectedMode,
            speedOverrideMPS: speedOverrideMPS
        )
        let safeETA = etaSec.isFinite ? max(0, etaSec) : 0
        let arrivalClock = L10n.formatArrivalTime(etaSeconds: safeETA)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSelectOption(option)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(L10n.formatETA(etaSec))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(isSelected ? WGPSTheme.mint : .primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let badge = option.localizedBadge, !badge.isEmpty {
                        let isFastest = option.isFastestBadge
                        let badgeTint = isFastest ? WGPSTheme.mint : WGPSTheme.amber
                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(isSelected && isFastest ? WGPSTheme.mintInk : badgeTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(
                                    isSelected && isFastest
                                        ? WGPSTheme.mint
                                        : badgeTint.opacity(0.16)
                                )
                            )
                            .lineLimit(1)
                    }
                }

                Text(option.localizedTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.92))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(L10n.formatDistance(option.totalDistance, imperial: useImperial))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    HStack(spacing: 3) {
                        Circle()
                            .fill(WGPSTheme.amber)
                            .frame(width: 5, height: 5)
                        Text(option.junctionCount == 1
                             ? L10n.tr("chooser.junction_one", option.junctionCount)
                             : L10n.tr("chooser.junction_many", option.junctionCount))
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Text(arrivalClock)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let advisory = option.advisoryNotices.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(WGPSTheme.amber)
                        Text(advisory)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(WGPSTheme.amber)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: fixedWidth, alignment: .leading)
            .frame(maxWidth: fixedWidth == nil ? .infinity : nil, alignment: .leading)
            .background(
                shape.fill(isSelected ? WGPSTheme.mint.opacity(0.13) : WGPSTheme.controlFill)
            )
            .overlay(
                shape.stroke(
                    isSelected ? WGPSTheme.mint.opacity(0.85) : WGPSTheme.panelStroke,
                    lineWidth: isSelected ? 1.5 : 1
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Compact Realism Quick-Row

    private var realismQuickRow: some View {
        let stopsSupported = selectedMode.supportsTrafficStops
        let stopsActive = stopsSupported && trafficStopsEnabled

        return HStack(spacing: 7) {
            // Traffic stops toggle chip
            Button {
                guard stopsSupported else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                trafficStopsEnabled.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(stopsActive ? WGPSTheme.amber : WGPSTheme.statusMuted.opacity(0.6))
                        .frame(width: 7, height: 7)
                    Text(L10n.tr("chooser.traffic_stops"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(stopsActive ? WGPSTheme.mint : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(stopsActive ? WGPSTheme.mint.opacity(0.14) : WGPSTheme.controlFill)
                )
                .overlay(
                    Capsule().stroke(stopsActive ? WGPSTheme.mint.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .opacity(stopsSupported ? 1.0 : 0.45)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!stopsSupported)

            // Speed indicator / slider toggle chip
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showSpeedSlider.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "speedometer")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WGPSTheme.mint)
                    Text(SpeedUnits.formatSpeed(effectiveCruiseMPS, imperial: useImperial))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: showSpeedSlider ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(
                    Capsule().fill(showSpeedSlider ? WGPSTheme.mint.opacity(0.14) : WGPSTheme.controlFill)
                )
                .overlay(
                    Capsule().stroke(showSpeedSlider ? WGPSTheme.mint.opacity(0.45) : Color.clear, lineWidth: 1)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr("chooser.adjust_speed_a11y"))

            // Save Route button
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSaveRoute()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: savedBannerVisible ? "checkmark" : "bookmark.fill")
                        .font(.caption2.weight(.semibold))
                    Text(savedBannerVisible ? L10n.tr("common.saved") : L10n.tr("common.save"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(savedBannerVisible ? WGPSTheme.mint : .primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Capsule().fill(WGPSTheme.controlFill))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canSaveRoute)
            .opacity(canSaveRoute ? 1.0 : 0.45)
        }
    }

    private var inlineSpeedSlider: some View {
        let speedDisplayRange: ClosedRange<Double> = {
            if useImperial {
                let low = SpeedUnits.speedValue(fromMPS: selectedMode.speedRangeMPS.lowerBound, imperial: true)
                let high = SpeedUnits.speedValue(fromMPS: selectedMode.speedRangeMPS.upperBound, imperial: true)
                return low...high
            }
            return selectedMode.speedRangeKMH
        }()

        let currentDisplaySpeed = min(
            speedDisplayRange.upperBound,
            max(speedDisplayRange.lowerBound, SpeedUnits.speedValue(fromMPS: effectiveCruiseMPS, imperial: useImperial))
        )

        return HStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { currentDisplaySpeed },
                    set: { newVal in
                        speedOverrideMPS = SpeedUnits.mps(fromDisplaySpeed: newVal, imperial: useImperial)
                    }
                ),
                in: speedDisplayRange
            )
            .tint(WGPSTheme.mint)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                speedOverrideMPS = nil
            } label: {
                Text(speedOverrideMPS == nil ? L10n.tr("common.auto") : L10n.tr("common.reset"))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(speedOverrideMPS == nil ? WGPSTheme.mint : WGPSTheme.mintInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(speedOverrideMPS == nil ? WGPSTheme.mint.opacity(0.16) : WGPSTheme.mint)
                    )
            }
            .buttonStyle(.plain)
            .disabled(speedOverrideMPS == nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(WGPSTheme.controlFill)
        )
    }

    // MARK: - Primary Start Navigation CTA

    private var startNavigationButton: some View {
        Button {
            guard let selected = selectedOption, canStartNavigation else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onStartNavigation(selected)
        } label: {
            Label(L10n.tr("chooser.start_navigation"), systemImage: "location.north.fill")
                .font(.headline.weight(.bold))
                .foregroundStyle(canStartNavigation ? WGPSTheme.mintInk : .secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    Capsule().fill(canStartNavigation ? WGPSTheme.mint : WGPSTheme.controlFill)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!canStartNavigation)
    }

    private func hasEndpointText(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func shortEndpointLabel(_ raw: String?, fallback: String) -> String {
        guard let raw else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        if let comma = trimmed.firstIndex(of: ",") {
            let prefix = String(trimmed[..<comma]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty { return prefix }
        }
        return trimmed
    }
}

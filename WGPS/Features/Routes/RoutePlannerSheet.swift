import CoreLocation
import MapKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WGPSCore

/// Multi-stop road-snapped route planner with 4-mode kinematics, realism controls,
/// live route preview, GPX import/export, and saved route replay.
struct RoutePlannerSheet: View {
    struct WaypointDraft: Identifiable, Equatable {
        let id: UUID
        var name: String
        var latitude: Double?
        var longitude: Double?

        init(id: UUID = UUID(), name: String, coordinate: CLLocationCoordinate2D? = nil) {
            self.id = id
            self.name = name
            self.latitude = coordinate?.latitude
            self.longitude = coordinate?.longitude
        }

        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude else { return nil }
            let geo = GeoCoordinate(latitude: latitude, longitude: longitude)
            return geo.isValid ? CLLocationCoordinate2D(latitude: latitude, longitude: longitude) : nil
        }

        mutating func setCoordinate(_ coord: CLLocationCoordinate2D, name: String) {
            self.latitude = coord.latitude
            self.longitude = coord.longitude
            self.name = name
        }
    }

    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    let initialStart: (name: String, coordinate: CLLocationCoordinate2D)?
    let initialDestination: (name: String, coordinate: CLLocationCoordinate2D)?
    let initialSavedRoute: SavedRoute?
    let initialImportedRoute: (name: String, route: SimulatedRoute)?
    @Binding var previewRoute: SimulatedRoute?
    var onRouteStarted: (SimulatedRoute) -> Void

    @State private var waypoints: [WaypointDraft] = []
    @State private var selectedMode: TravelMode = .drive
    @State private var localRealism: RealismConfig = .defaultFor(mode: .drive)
    @State private var localSpeedOverrideMPS: Double? = nil
    @State private var userEditedTrafficToggle = false

    @State private var builtRoute: SimulatedRoute?
    @State private var isFromCustomGPX = false
    @State private var customRouteName: String?
    @State private var isBuilding = false
    @State private var buildError: String?
    @State private var buildGeneration: UInt64 = 0
    @State private var buildTask: Task<Void, Never>?

    @State private var editingWaypointID: UUID?
    @State private var showGPXImporter = false
    @State private var showSaveAlert = false
    @State private var saveRouteName = ""
    @State private var savedBannerVisible = false
    @State private var exportedGPXURL: URL?

    private static var gpxContentTypes: [UTType] {
        var types: [UTType] = [.xml, .data]
        if let gpx = UTType("com.topografix.gpx") {
            types.insert(gpx, at: 0)
        } else if let gpxExt = UTType(filenameExtension: "gpx") {
            types.insert(gpxExt, at: 0)
        }
        return types
    }

    init(
        initialStart: (name: String, coordinate: CLLocationCoordinate2D)? = nil,
        initialDestination: (name: String, coordinate: CLLocationCoordinate2D)? = nil,
        initialSavedRoute: SavedRoute? = nil,
        initialImportedRoute: (name: String, route: SimulatedRoute)? = nil,
        previewRoute: Binding<SimulatedRoute?>,
        onRouteStarted: @escaping (SimulatedRoute) -> Void
    ) {
        self.initialStart = initialStart
        self.initialDestination = initialDestination
        self.initialSavedRoute = initialSavedRoute
        self.initialImportedRoute = initialImportedRoute
        self._previewRoute = previewRoute
        self.onRouteStarted = onRouteStarted
    }

    private var useImperial: Bool {
        localRealism.useImperialUnits
    }

    private var validCoordinates: [CLLocationCoordinate2D] {
        waypoints.compactMap(\.coordinate)
    }

    private var effectiveCruiseMPS: Double {
        if let override = localSpeedOverrideMPS {
            return override
        }
        if selectedMode == .drive, let route = builtRoute {
            return route.suggestedDriveSpeedMPS
        }
        return selectedMode.defaultSpeedMPS
    }

    private var estimatedDurationSeconds: Double {
        guard let route = builtRoute, route.totalDistance > 0 else { return 0 }
        return route.totalDistance / max(0.5, effectiveCruiseMPS)
    }

    private var junctionCount: Int {
        builtRoute?.events.filter { $0.kind == .junction }.count ?? 0
    }

    var body: some View {
        let _ = appLanguageRaw
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    waypointsCard
                    modePickerCard
                    previewCard
                    realismCard
                    gpxToolsCard
                    if !session.savedRoutes.isEmpty {
                        savedRoutesCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(WGPSTheme.background.ignoresSafeArea())
            .navigationTitle(L10n.tr("planner.title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("common.close")) {
                        buildTask?.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let route = builtRoute {
                        Button(L10n.tr("common.start")) {
                            startRoute(route)
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(WGPSTheme.mint)
                    }
                }
            }
            .onAppear {
                bootstrapInitialState()
            }
            .onDisappear {
                buildTask?.cancel()
            }
            .sheet(item: Binding(
                get: { editingWaypointID.flatMap { id in waypoints.first(where: { $0.id == id }) } },
                set: { if $0 == nil { editingWaypointID = nil } }
            )) { draft in
                WaypointSearchSheet(
                    title: waypointRoleTitle(for: draft.id),
                    anchorCoordinate: session.effectiveAnchorCoordinate,
                    favorites: session.favorites
                ) { name, coord in
                    if let idx = waypoints.firstIndex(where: { $0.id == draft.id }) {
                        waypoints[idx].setCoordinate(coord, name: name)
                        isFromCustomGPX = false
                        customRouteName = nil
                        scheduleRouteBuild()
                    }
                    editingWaypointID = nil
                }
                .presentationDetents([.medium, .large])
            }
            .fileImporter(
                isPresented: $showGPXImporter,
                allowedContentTypes: Self.gpxContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        importGPX(from: url)
                    }
                case .failure(let error):
                    buildError = L10n.localizedErrorMessage(for: error)
                }
            }
            .alert(L10n.tr("planner.save_alert_title"), isPresented: $showSaveAlert) {
                TextField(L10n.tr("planner.save_alert_placeholder"), text: $saveRouteName)
                Button(L10n.tr("common.cancel"), role: .cancel) {}
                Button(L10n.tr("common.save")) {
                    commitSaveRoute()
                }
            } message: {
                Text(L10n.tr("planner.save_alert_message"))
            }
        }
    }

    // MARK: - Waypoints Card

    private var waypointsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.tr("planner.stops"), systemImage: "map")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    waypoints.reverse()
                    isFromCustomGPX = false
                    scheduleRouteBuild()
                } label: {
                    Label(L10n.tr("common.swap"), systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WGPSTheme.mint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(WGPSTheme.mint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 0) {
                ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, wp in
                    waypointRow(wp, index: index, total: waypoints.count)
                    if index < waypoints.count - 1 {
                        Divider()
                            .overlay(WGPSTheme.panelStroke)
                            .padding(.leading, 34)
                    }
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let newStop = WaypointDraft(name: "")
                let insertIdx = max(1, waypoints.count - 1)
                waypoints.insert(newStop, at: insertIdx)
                editingWaypointID = newStop.id
            } label: {
                Label(L10n.tr("planner.add_stop"), systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WGPSTheme.mint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func waypointRow(_ wp: WaypointDraft, index: Int, total: Int) -> some View {
        let isStart = index == 0
        let isEnd = index == total - 1
        let dotColor: Color = isStart ? WGPSTheme.mint : (isEnd ? WGPSTheme.rose : WGPSTheme.amber)
        let roleLabel = isStart
            ? L10n.tr("chooser.start_label")
            : (isEnd ? L10n.tr("chooser.destination_label") : L10n.tr("planner.stop_numbered", index))
        let placeholderText = isStart
            ? L10n.tr("chooser.choose_start")
            : (isEnd ? L10n.tr("chooser.choose_destination") : L10n.tr("planner.choose_stop_placeholder", index))

        return HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 10, height: 10)
                .shadow(color: dotColor.opacity(0.6), radius: 3)
                .frame(width: 20)

            Button {
                editingWaypointID = wp.id
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(roleLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let coord = wp.coordinate {
                        Text(wp.name.isEmpty ? CoordinateParser.formatDecimal(coord.geoCoordinate, precision: 5) : wp.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    } else {
                        Text(placeholderText)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if total > 2 {
                HStack(spacing: 4) {
                    if index > 0 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                waypoints.swapAt(index, index - 1)
                            }
                            isFromCustomGPX = false
                            scheduleRouteBuild()
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(WGPSTheme.controlFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("planner.move_up_a11y", roleLabel))
                    }

                    if index < total - 1 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                waypoints.swapAt(index, index + 1)
                            }
                            isFromCustomGPX = false
                            scheduleRouteBuild()
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 24, height: 24)
                                .background(WGPSTheme.controlFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("planner.move_down_a11y", roleLabel))
                    }

                    if !isStart && !isEnd {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                waypoints.remove(at: index)
                            }
                            isFromCustomGPX = false
                            scheduleRouteBuild()
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(WGPSTheme.rose)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("planner.remove_stop_a11y", roleLabel))
                    }
                }
            }
        }
    }

    // MARK: - Mode Picker

    private var modePickerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("planner.travel_mode"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                ForEach(TravelMode.allCases) { mode in
                    let selected = selectedMode == mode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selectMode(mode)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: mode.sfSymbol)
                                .font(.body.weight(.semibold))
                            Text(mode.localizedName)
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(SpeedUnits.formatSpeed(mode.defaultSpeedMPS, imperial: useImperial))
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .opacity(selected ? 0.85 : 0.65)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(selected ? WGPSTheme.mintInk : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(selected ? WGPSTheme.mint : WGPSTheme.controlFill)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(16)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Live Road-Snapped Preview Card

    private var previewCard: some View {
        VStack(spacing: 14) {
            if isBuilding {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(WGPSTheme.mint)
                    Text(L10n.tr("planner.building"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if let route = builtRoute {
                HStack(spacing: 0) {
                    previewMetric(
                        value: L10n.formatDistance(route.totalDistance, imperial: useImperial),
                        label: L10n.tr("planner.distance"),
                        tint: .primary
                    )
                    Rectangle().fill(WGPSTheme.panelStroke).frame(width: 1, height: 28)
                    previewMetric(
                        value: L10n.formatETA(estimatedDurationSeconds),
                        label: L10n.tr("planner.est_time"),
                        tint: WGPSTheme.mint
                    )
                    Rectangle().fill(WGPSTheme.panelStroke).frame(width: 1, height: 28)
                    previewMetric(
                        value: "\(junctionCount)",
                        label: junctionCount == 1 ? L10n.tr("planner.junction_one") : L10n.tr("planner.junction_many"),
                        tint: WGPSTheme.amber
                    )
                }

                if let customRouteName, isFromCustomGPX {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text.fill")
                            .font(.caption)
                            .foregroundStyle(WGPSTheme.mint)
                        Text(L10n.tr("planner.gpx_track", customRouteName))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        saveRouteName = suggestedRouteName()
                        showSaveAlert = true
                    } label: {
                        Label(savedBannerVisible ? L10n.tr("common.saved") : L10n.tr("planner.save_route"), systemImage: savedBannerVisible ? "checkmark" : "bookmark.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(savedBannerVisible ? WGPSTheme.mint : .primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(WGPSTheme.controlFill))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        startRoute(route)
                    } label: {
                        Label(L10n.tr("planner.start_route"), systemImage: "play.fill")
                            .font(.headline)
                            .foregroundStyle(WGPSTheme.mintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Capsule().fill(WGPSTheme.mint))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if let buildError {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(WGPSTheme.amber)
                    Text(buildError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "road.lanes")
                        .foregroundStyle(WGPSTheme.mint)
                    Text(L10n.tr("planner.empty_hint"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
            }
        }
        .padding(16)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func previewMetric(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Realism Quick Controls

    private var realismCard: some View {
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

        return VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("planner.realism_controls"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            // Speed Slider + Auto Reset
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("planner.target_speed"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(SpeedUnits.formatSpeed(effectiveCruiseMPS, imperial: useImperial))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(WGPSTheme.mint)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        localSpeedOverrideMPS = nil
                    } label: {
                        Text(localSpeedOverrideMPS == nil ? L10n.tr("common.auto") : L10n.tr("common.reset_auto"))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(localSpeedOverrideMPS == nil ? WGPSTheme.mint : WGPSTheme.mintInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(localSpeedOverrideMPS == nil ? WGPSTheme.mint.opacity(0.16) : WGPSTheme.mint)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(localSpeedOverrideMPS == nil)
                }

                Slider(
                    value: Binding(
                        get: { currentDisplaySpeed },
                        set: { newVal in
                            localSpeedOverrideMPS = SpeedUnits.mps(fromDisplaySpeed: newVal, imperial: useImperial)
                        }
                    ),
                    in: speedDisplayRange
                )
                .tint(WGPSTheme.mint)
            }

            Divider().overlay(WGPSTheme.panelStroke)

            Toggle(isOn: Binding(
                get: { localRealism.trafficStopsEnabled && selectedMode.supportsTrafficStops },
                set: { enabled in
                    userEditedTrafficToggle = true
                    localRealism.trafficStopsEnabled = enabled
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("chooser.traffic_stops"))
                        .font(.subheadline.weight(.medium))
                    Text(selectedMode.supportsTrafficStops
                         ? L10n.tr("planner.traffic_stops_detail")
                         : L10n.tr("planner.traffic_stops_unavailable"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(WGPSTheme.mint)
            .disabled(!selectedMode.supportsTrafficStops)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.tr("planner.pace_variation"))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Int((localRealism.paceVariation * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(WGPSTheme.mint)
                }
                Slider(value: $localRealism.paceVariation, in: 0.0...1.0, step: 0.05)
                    .tint(WGPSTheme.mint)
            }

            Toggle(L10n.tr("planner.gps_micro_drift"), isOn: $localRealism.movingDriftEnabled)
                .font(.subheadline.weight(.medium))
                .tint(WGPSTheme.mint)

            Toggle(L10n.tr("planner.loop_route"), isOn: $localRealism.loopRoute)
                .font(.subheadline.weight(.medium))
                .tint(WGPSTheme.mint)
        }
        .padding(16)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - GPX Import / Export

    private var gpxToolsCard: some View {
        HStack(spacing: 10) {
            Button {
                showGPXImporter = true
            } label: {
                Label(L10n.tr("planner.import_gpx"), systemImage: "square.and.arrow.down")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(WGPSTheme.controlFill))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

            if let exportURL = exportedGPXURL {
                ShareLink(item: exportURL) {
                    Label(L10n.tr("planner.export_gpx"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(WGPSTheme.mint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(WGPSTheme.mint.opacity(0.14)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {} label: {
                    Label(L10n.tr("planner.export_gpx"), systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(WGPSTheme.controlFill))
                }
                .buttonStyle(.plain)
                .disabled(true)
                .opacity(0.45)
            }
        }
        .padding(14)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Saved Routes Quick Replay

    private var savedRoutesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("planner.saved_routes"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                ForEach(session.savedRoutes) { saved in
                    HStack(spacing: 10) {
                        Button {
                            loadSavedRoute(saved)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: saved.mode.sfSymbol)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(WGPSTheme.mintInk)
                                    .frame(width: 30, height: 30)
                                    .background(WGPSTheme.mint, in: Circle())

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(saved.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(L10n.tr("planner.saved_route_meta", saved.mode.localizedName, saved.waypoints.count))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            session.removeSavedRoute(saved.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(WGPSTheme.rose)
                                .frame(width: 30, height: 30)
                                .background(WGPSTheme.controlFill, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("planner.delete_route_a11y", saved.name))
                    }
                    .padding(10)
                    .background(WGPSTheme.controlFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(16)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - Logic

    private func bootstrapInitialState() {
        selectedMode = session.travelMode
        localRealism = session.realism
        localSpeedOverrideMPS = session.speedOverrideMPS

        if let imported = initialImportedRoute {
            isFromCustomGPX = true
            customRouteName = imported.name
            builtRoute = imported.route
            previewRoute = imported.route
            let firstCoord = imported.route.coordinates.first?.clCoordinate
            let lastCoord = imported.route.coordinates.last?.clCoordinate
            waypoints = [
                WaypointDraft(name: L10n.tr("planner.gpx_start"), coordinate: firstCoord),
                WaypointDraft(name: imported.name, coordinate: lastCoord)
            ]
            refreshExportableGPX(for: imported.route)
            return
        }

        if let saved = initialSavedRoute {
            loadSavedRoute(saved)
            return
        }

        let startDraft: WaypointDraft
        if let initialStart {
            startDraft = WaypointDraft(name: initialStart.name, coordinate: initialStart.coordinate)
        } else if let anchor = session.effectiveAnchorCoordinate {
            startDraft = WaypointDraft(name: L10n.tr("map.target.current_location"), coordinate: anchor)
        } else {
            startDraft = WaypointDraft(name: "")
        }

        let destDraft: WaypointDraft
        if let initialDestination {
            destDraft = WaypointDraft(name: initialDestination.name, coordinate: initialDestination.coordinate)
        } else {
            destDraft = WaypointDraft(name: "")
        }

        waypoints = [startDraft, destDraft]
        if validCoordinates.count >= 2 {
            scheduleRouteBuild()
        } else if let active = session.activeRoute {
            refreshExportableGPX(for: active)
        }
    }

    private func selectMode(_ mode: TravelMode) {
        selectedMode = mode
        localSpeedOverrideMPS = nil
        if !userEditedTrafficToggle {
            localRealism.trafficStopsEnabled = mode.defaultTrafficStopsEnabled
        }
        if !isFromCustomGPX {
            scheduleRouteBuild()
        }
    }

    private func loadSavedRoute(_ saved: SavedRoute) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        selectedMode = saved.mode
        localSpeedOverrideMPS = nil
        if !userEditedTrafficToggle {
            localRealism.trafficStopsEnabled = saved.mode.defaultTrafficStopsEnabled
        }
        isFromCustomGPX = false
        customRouteName = saved.name
        waypoints = saved.waypoints.map {
            WaypointDraft(name: $0.name, coordinate: $0.coordinate)
        }
        if waypoints.count < 2 {
            waypoints.append(WaypointDraft(name: ""))
        }
        scheduleRouteBuild()
    }

    private func scheduleRouteBuild() {
        buildTask?.cancel()
        let coords = validCoordinates
        guard coords.count >= 2 else {
            isBuilding = false
            builtRoute = nil
            previewRoute = nil
            buildError = nil
            exportedGPXURL = nil
            return
        }

        buildGeneration &+= 1
        let gen = buildGeneration
        let mode = selectedMode
        isBuilding = true
        buildError = nil

        buildTask = Task {
            do {
                let route = try await RouteBuilder.buildRoadSnappedRoute(waypoints: coords, mode: mode)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard gen == buildGeneration else { return }
                    builtRoute = route
                    previewRoute = route
                    isBuilding = false
                    refreshExportableGPX(for: route)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard gen == buildGeneration else { return }
                    isBuilding = false
                    builtRoute = nil
                    previewRoute = nil
                    exportedGPXURL = nil
                    buildError = L10n.localizedErrorMessage(for: error)
                }
            }
        }
    }

    private func importGPX(from url: URL) {
        do {
            let track = try RouteBuilder.parseGPX(from: url)
            let clCoords = track.coordinates.map(\.clCoordinate)
            guard clCoords.count >= 2 else {
                buildError = L10n.tr("error.gpx_min_points_route")
                return
            }
            let route = RouteBuilder.buildCustomRoute(coordinates: clCoords)
            let label = track.name ?? url.deletingPathExtension().lastPathComponent
            isFromCustomGPX = true
            customRouteName = label
            buildError = nil
            builtRoute = route
            previewRoute = route
            waypoints = [
                WaypointDraft(name: L10n.tr("planner.gpx_start"), coordinate: clCoords.first),
                WaypointDraft(name: label, coordinate: clCoords.last)
            ]
            refreshExportableGPX(for: route)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            buildError = L10n.localizedErrorMessage(for: error)
        }
    }

    private func refreshExportableGPX(for route: SimulatedRoute) {
        let name = customRouteName ?? suggestedRouteName()
        let gpxString = RouteBuilder.exportGPX(route: route, name: name)
        let safeFile = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeFile.isEmpty ? "WGPS-Route" : safeFile) + ".gpx"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        if let data = gpxString.data(using: .utf8) {
            do {
                try data.write(to: url, options: .atomic)
                exportedGPXURL = url
            } catch {
                exportedGPXURL = nil
            }
        } else {
            exportedGPXURL = nil
        }
    }

    private func suggestedRouteName() -> String {
        let first = waypoints.first?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let last = waypoints.last?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !first.isEmpty && !last.isEmpty {
            return "\(first) → \(last)"
        }
        if !last.isEmpty {
            return L10n.tr("planner.route_to", last)
        }
        return L10n.tr("planner.wgps_mode_route", selectedMode.localizedName)
    }

    private func commitSaveRoute() {
        let savedWaypoints: [SavedWaypoint] = waypoints.compactMap { wp in
            guard let coord = wp.coordinate else { return nil }
            let label = wp.name.isEmpty
                ? CoordinateParser.formatDecimal(coord.geoCoordinate, precision: 4)
                : wp.name
            return SavedWaypoint(
                id: UUID(),
                name: label,
                latitude: coord.latitude,
                longitude: coord.longitude
            )
        }
        guard savedWaypoints.count >= 2 else { return }
        let trimmed = saveRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.saveRoute(
            name: trimmed.isEmpty ? suggestedRouteName() : trimmed,
            waypoints: savedWaypoints,
            mode: selectedMode
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        savedBannerVisible = true
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            savedBannerVisible = false
        }
    }

    private func startRoute(_ route: SimulatedRoute) {
        guard pairing.hasPairingFile else {
            session.lastErrorMessage = L10n.tr("error.pairing_required_route")
            dismiss()
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if session.travelMode != selectedMode {
            session.switchTravelMode(selectedMode)
        }
        session.updateRealism(localRealism)
        session.setSpeedOverride(mps: localSpeedOverrideMPS)
        let rawDestinationName = waypoints.last?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDestinationName: String? = {
            if let rawDestinationName, !rawDestinationName.isEmpty {
                return rawDestinationName
            }
            if let customRouteName {
                let trimmed = customRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            return nil
        }()
        session.startRoute(
            route,
            mode: selectedMode,
            destinationName: resolvedDestinationName,
            pairingPath: pairing.pairingPath
        )
        previewRoute = nil
        onRouteStarted(route)
        dismiss()
    }

    private func waypointRoleTitle(for id: UUID) -> String {
        guard let idx = waypoints.firstIndex(where: { $0.id == id }) else { return L10n.tr("planner.pick_stop") }
        if idx == 0 { return L10n.tr("planner.choose_start_title") }
        if idx == waypoints.count - 1 { return L10n.tr("planner.choose_destination_title") }
        return L10n.tr("planner.choose_stop_title", idx)
    }
}

// MARK: - Waypoint Search & Coordinate Picker Sheet

struct WaypointSearchSheet: View {
    let title: String
    let anchorCoordinate: CLLocationCoordinate2D?
    var anchorLabel: String? = nil
    let favorites: [SavedPlace]
    var onSelect: (String, CLLocationCoordinate2D) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue
    @StateObject private var completer = PlaceSearchCompleter()
    @State private var query = ""
    @FocusState private var isFocused: Bool

    private var parsedCoordinate: GeoCoordinate? {
        CoordinateParser.parse(query)
    }

    private var resolvedAnchorLabel: String {
        let trimmed = anchorLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? L10n.tr("map.target.current_location") : trimmed
    }

    var body: some View {
        let _ = appLanguageRaw
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField(L10n.tr("planner.search.placeholder"), text: $query)
                            .focused($isFocused)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onChange(of: query) { _, text in
                                completer.query = text
                            }
                            .onSubmit {
                                if let coord = parsedCoordinate {
                                    selectCoordinate(coord)
                                } else if let first = completer.results.first {
                                    resolve(first)
                                }
                            }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                completer.query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let coord = parsedCoordinate {
                    Section(L10n.tr("planner.search.coordinates")) {
                        Button {
                            selectCoordinate(coord)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "scope")
                                    .foregroundStyle(WGPSTheme.mint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.tr("planner.search.use_coord", CoordinateParser.formatDecimal(coord, precision: 5)))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(WGPSTheme.mint)
                                    Text(CoordinateParser.formatCardinals(coord))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !query.isEmpty && !completer.results.isEmpty {
                    Section(L10n.tr("planner.search.places")) {
                        ForEach(completer.results.prefix(8), id: \.self) { completion in
                            Button {
                                resolve(completion)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(completion.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if !completion.subtitle.isEmpty {
                                        Text(completion.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                if query.isEmpty {
                    if let anchor = anchorCoordinate {
                        Section(L10n.tr("planner.search.quick_pick")) {
                            Button {
                                onSelect(resolvedAnchorLabel, anchor)
                            } label: {
                                Label(L10n.tr("planner.search.use_coord", resolvedAnchorLabel), systemImage: "location.fill")
                                    .foregroundStyle(WGPSTheme.mint)
                            }
                        }
                    }

                    if !favorites.isEmpty {
                        Section(L10n.tr("planner.search.favorites")) {
                            ForEach(favorites.prefix(8)) { fav in
                                Button {
                                    onSelect(fav.name, fav.coordinate)
                                } label: {
                                    HStack {
                                        Image(systemName: "star.fill")
                                            .foregroundStyle(WGPSTheme.amber)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(fav.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(.primary)
                                            Text(CoordinateParser.formatDecimal(fav.coordinate.geoCoordinate, precision: 5))
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("common.cancel")) { dismiss() }
                }
            }
            .onAppear {
                isFocused = true
            }
        }
    }

    private func selectCoordinate(_ coord: GeoCoordinate) {
        let formatted = CoordinateParser.formatDecimal(coord, precision: 5)
        onSelect(formatted, coord.clCoordinate)
    }

    private func resolve(_ completion: MKLocalSearchCompletion) {
        Task {
            let request = MKLocalSearch.Request(completion: completion)
            if let response = try? await MKLocalSearch(request: request).start(),
               let item = response.mapItems.first {
                let coord = item.placemark.coordinate
                let label = item.name ?? completion.title
                await MainActor.run {
                    onSelect(label, coord)
                }
            }
        }
    }
}

import CoreLocation
import MapKit
import NetworkExtension
import SwiftUI
import UIKit
import WGPSCore

/// Primary full-bleed Mirrage-inspired map experience for WGPS.
struct MapHomeView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("wgps.mapStyleIndex") private var mapStyleIndex = 0
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    @StateObject private var searchCompleter = PlaceSearchCompleter()
    @StateObject private var geocoder = ReverseGeocoder()

    // Camera & map interaction state
    @State private var position: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var mapCenterCoordinate = CLLocationCoordinate2D(latitude: 37.3349, longitude: -122.0090)
    @State private var isFollowing3D = false

    // Pin & Mirrage Center-Pin Aim Mode
    @State private var selectedPin: CLLocationCoordinate2D?
    @State private var selectedPinName: String?
    @State private var spoofedPlaceName: String?
    @State private var isAimMode = false
    @State private var aimCoordinate: CLLocationCoordinate2D?
    @State private var aimPlaceName: String?
    @State private var pinSelected = false
    @State private var isDraggingPin = false
    @State private var suppressNextMapTap = false

    // Unified Search & Clipboard Coordinates
    @State private var searchText = ""
    @FocusState private var searchFocused: Bool
    @State private var clipboardCoordinate: GeoCoordinate?
    @State private var lastClipboardChangeCount = -1
    @State private var hasClipboardText = false

    // Route preview, live Google Maps-style chooser & modal presentation
    @State private var previewRoute: SimulatedRoute?
    @State private var routeSheetContext: RouteSheetContext?
    @State private var showPlacesSheet = false
    @State private var showSettingsSheet = false
    @State private var showStepsSheet = false
    @State private var droppedReasonAlert: String?

    // Live Multi-Route Chooser State
    @State private var isRouteChooserActive = false
    @State private var chooserStart: (name: String, coordinate: CLLocationCoordinate2D)?
    @State private var chooserDestination: (name: String, coordinate: CLLocationCoordinate2D)?
    @State private var chooserMode: TravelMode = .drive
    @State private var chooserSpeedOverrideMPS: Double? = nil
    @State private var chooserTrafficStopsEnabled = true
    @State private var chooserUserEditedTrafficStops = false
    @State private var chooserOptions: [RouteOption] = []
    @State private var selectedRouteOptionID: UUID? = nil
    @State private var isLoadingChooserRoutes = false
    @State private var chooserErrorMessage: String? = nil
    @State private var chooserBuildGeneration: UInt64 = 0
    @State private var chooserBuildTask: Task<Void, Never>?
    @State private var chooserSearchTarget: ChooserEndpoint? = nil
    @State private var showChooserSaveAlert = false
    @State private var chooserSaveRouteName = ""
    @State private var chooserSavedBannerVisible = false
    @State private var chooserSavedFeedbackTask: Task<Void, Never>?

    // Transient feedback toast
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

    private enum ChooserEndpoint: String, Identifiable {
        case start
        case destination

        var id: String { rawValue }
    }

    private struct RouteSheetContext: Identifiable {
        let id = UUID()
        var start: (name: String, coordinate: CLLocationCoordinate2D)?
        var destination: (name: String, coordinate: CLLocationCoordinate2D)?
        var savedRoute: SavedRoute?
        var importedRoute: (name: String, route: SimulatedRoute)?
    }

    private var mapStyle: MapStyle {
        switch mapStyleIndex {
        case 1: return .hybrid(elevation: .realistic)
        case 2: return .imagery(elevation: .realistic)
        default: return .standard(elevation: .realistic)
        }
    }

    private var mapStyleIcon: String {
        switch mapStyleIndex {
        case 1: return "globe.americas.fill"
        case 2: return "sparkles.rectangle.stack.fill"
        default: return "map.fill"
        }
    }

    private var mapStyleLabel: String {
        switch mapStyleIndex {
        case 1: return L10n.tr("map.style.hybrid")
        case 2: return L10n.tr("map.style.satellite")
        default: return L10n.tr("map.style.standard")
        }
    }

    private var parsedSearchCoordinate: GeoCoordinate? {
        CoordinateParser.parse(searchText)
    }

    private var isSearchDropdownVisible: Bool {
        parsedSearchCoordinate != nil || (!searchText.isEmpty && !searchCompleter.results.isEmpty)
    }

    private var activeTargetCoordinate: CLLocationCoordinate2D? {
        if isAimMode {
            return aimCoordinate ?? mapCenterCoordinate
        }
        return selectedPin ?? session.simulated
    }

    private var explicitDestinationCoordinate: CLLocationCoordinate2D? {
        isAimMode ? (aimCoordinate ?? mapCenterCoordinate) : selectedPin
    }

    private var activeTargetName: String {
        if isAimMode {
            return aimPlaceName ?? L10n.tr("map.target.aimed")
        }
        if selectedPin != nil {
            return selectedPinName ?? L10n.tr("map.target.dropped_pin")
        }
        if session.simulated != nil {
            return spoofedPlaceName ?? L10n.tr("map.target.spoofed")
        }
        return L10n.tr("map.target.tap_to_pick")
    }

    /// True when already spoofing AND the user's selected/aimed target is > 3m away from `session.simulated`.
    private var shouldShowMoveHere: Bool {
        guard session.isSpoofing,
              let target = activeTargetCoordinate,
              let currentSpoof = session.simulated else {
            return false
        }
        return target.geoCoordinate.distance(to: currentSpoof.geoCoordinate) > 3.0
    }

    private var displayedRoute: SimulatedRoute? {
        session.activeRoute ?? previewRoute
    }

    private var selectedChooserOption: RouteOption? {
        guard let selectedRouteOptionID else { return chooserOptions.first }
        return chooserOptions.first(where: { $0.id == selectedRouteOptionID }) ?? chooserOptions.first
    }

    var body: some View {
        let _ = appLanguageRaw
        ZStack {
            // MARK: - Full-Bleed MapKit Layer
            MapReader { proxy in
                Map(position: $position) {
                    UserAnnotation()

                    // Live Multi-Route Chooser Mode OR Active / Preview Road-Snapped Route
                    if isRouteChooserActive && !session.isRouteActive {
                        // Unselected alternate routes drawn underneath in translucent cool grey/white
                        ForEach(chooserOptions.filter { $0.id != selectedChooserOption?.id }) { option in
                            if option.route.coordinates.count > 1 {
                                MapPolyline(coordinates: option.route.coordinates.map(\.clCoordinate))
                                    .stroke(
                                        Color.white.opacity(0.32),
                                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                                    )
                            }
                        }

                        // Selected route drawn on top in bright glowing mint
                        if let selected = selectedChooserOption, selected.route.coordinates.count > 1 {
                            MapPolyline(coordinates: selected.route.coordinates.map(\.clCoordinate))
                                .stroke(
                                    WGPSTheme.mint.opacity(0.28),
                                    style: StrokeStyle(lineWidth: 11, lineCap: .round, lineJoin: .round)
                                )
                            MapPolyline(coordinates: selected.route.coordinates.map(\.clCoordinate))
                                .stroke(
                                    WGPSTheme.mint,
                                    style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                                )

                            // Detected Junction Amber Markers
                            ForEach(selected.route.events.filter { $0.kind == .junction }) { event in
                                Annotation("", coordinate: event.coordinate.clCoordinate, anchor: .center) {
                                    junctionMarker(for: event)
                                }
                            }

                            // Start Dot
                            if let startCoord = selected.route.coordinates.first?.clCoordinate {
                                Annotation("", coordinate: startCoord, anchor: .center) {
                                    routeStartMarker
                                }
                            }

                            // Destination Pin
                            if let destCoord = selected.route.coordinates.last?.clCoordinate {
                                Annotation("", coordinate: destCoord, anchor: .bottom) {
                                    destinationMarker
                                }
                            }
                        } else {
                            if let startCoord = chooserStart?.coordinate {
                                Annotation("", coordinate: startCoord, anchor: .center) {
                                    routeStartMarker
                                }
                            }
                            if let destCoord = chooserDestination?.coordinate {
                                Annotation("", coordinate: destCoord, anchor: .bottom) {
                                    destinationMarker
                                }
                            }
                        }

                        // Tappable Floating ETA Pills on Alternate Routes
                        ForEach(chooserOptions.filter { $0.id != selectedChooserOption?.id }) { option in
                            if option.route.coordinates.count > 1 {
                                Annotation("", coordinate: option.midpointCoordinate, anchor: .center) {
                                    routeETAPill(for: option, isSelected: false)
                                }
                            }
                        }

                        // Selected Route Floating ETA Pill (shown above alternates when comparing routes)
                        if chooserOptions.count > 1,
                           let selected = selectedChooserOption,
                           selected.route.coordinates.count > 1 {
                            Annotation("", coordinate: selected.midpointCoordinate, anchor: .center) {
                                routeETAPill(for: selected, isSelected: true)
                            }
                        }
                    } else if let route = displayedRoute, route.coordinates.count > 1 {
                        MapPolyline(coordinates: route.coordinates.map(\.clCoordinate))
                            .stroke(
                                WGPSTheme.routeRemaining,
                                style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
                            )

                        if session.activeRoute != nil, let snapshot = session.routeSnapshot {
                            let traveled = traveledCoordinates(for: route, snapshot: snapshot)
                            if traveled.count > 1 {
                                MapPolyline(coordinates: traveled)
                                    .stroke(
                                        WGPSTheme.routeTraveled,
                                        style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
                                    )
                            }
                        }

                        // Detected Junction Annotations
                        ForEach(route.events.filter { $0.kind == .junction }) { event in
                            Annotation("", coordinate: event.coordinate.clCoordinate, anchor: .center) {
                                junctionMarker(for: event)
                            }
                        }

                        // Destination Pin
                        if let destination = route.coordinates.last?.clCoordinate {
                            Annotation("", coordinate: destination, anchor: .bottom) {
                                destinationMarker
                            }
                        }
                    }

                    // Dropped Target Pin (hidden during Aim Mode, Route Chooser Mode, and active routes)
                    if !isAimMode, !isRouteChooserActive, !session.isRouteActive, let pin = selectedPin {
                        Annotation("", coordinate: pin, anchor: .bottom) {
                            MapDropPin(
                                selected: pinSelected,
                                isDragging: isDraggingPin,
                                onSelect: {
                                    searchFocused = false
                                    suppressNextMapTap = true
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                                        pinSelected.toggle()
                                    }
                                    clearMapTapSuppressionSoon(0.06)
                                },
                                onRemove: {
                                    suppressNextMapTap = true
                                    withAnimation {
                                        selectedPin = nil
                                        selectedPinName = nil
                                        pinSelected = false
                                    }
                                    clearMapTapSuppressionSoon(0.06)
                                },
                                onDragBegan: {
                                    searchFocused = false
                                    suppressNextMapTap = true
                                    pinSelected = false
                                    isDraggingPin = true
                                },
                                onDragMoved: { globalPoint in
                                    if let coord = proxy.convert(globalPoint, from: GlobalCoordinateSpace.global) {
                                        selectedPin = coord
                                    }
                                },
                                onDragEnded: {
                                    isDraggingPin = false
                                    if let coord = selectedPin {
                                        reverseGeocodePin(coord, debounced: false)
                                    }
                                    clearMapTapSuppressionSoon(0.15)
                                }
                            )
                        }
                    }

                    // Pulsing Spoofed Location Beacon with Directional Heading Arrow
                    if let sim = session.simulated {
                        Annotation("", coordinate: sim, anchor: .center) {
                            SpoofBeaconAnnotation(
                                headingDegrees: session.simulatedHeading,
                                isMoving: session.isRouteActive && !session.isRoutePaused && !session.isRouteArrived && !(session.routeSnapshot?.phase.isStoppedAtLight ?? false),
                                isStoppedAtLight: session.routeSnapshot?.phase.isStoppedAtLight ?? false
                            )
                        }
                    }
                }
                .mapStyle(mapStyle)
                .mapControlVisibility(.hidden)
                .ignoresSafeArea()
                .onMapCameraChange(frequency: .continuous) { context in
                    mapCenterCoordinate = context.region.center
                    if isFollowing3D && position.positionedByUser {
                        isFollowing3D = false
                    }
                    if isAimMode {
                        aimCoordinate = context.region.center
                        reverseGeocodeAim(context.region.center)
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in
                            if isFollowing3D {
                                isFollowing3D = false
                            }
                        }
                )
                .onTapGesture(coordinateSpace: GlobalCoordinateSpace.global) { point in
                    if searchFocused {
                        searchFocused = false
                        return
                    }
                    guard !suppressNextMapTap, !isDraggingPin, !isAimMode, !session.isRouteActive else {
                        return
                    }
                    if isRouteChooserActive {
                        // In Chooser Mode without a destination yet, tapping the map picks the destination immediately.
                        guard chooserDestination == nil,
                              let coord = proxy.convert(point, from: GlobalCoordinateSpace.global) else {
                            return
                        }
                        pickChooserDestinationFromMap(coord)
                        return
                    }
                    pinSelected = false
                    if let coord = proxy.convert(point, from: GlobalCoordinateSpace.global) {
                        dropPin(at: coord, name: nil)
                    }
                }
            }
            .background(WGPSTheme.background.ignoresSafeArea())

            // MARK: - Center-Pin Aim Mode Reticle
            if isAimMode && !isRouteChooserActive && !session.isRouteActive {
                AimReticleOverlay(coordinate: aimCoordinate ?? mapCenterCoordinate)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
            }

            // MARK: - Overlay Chrome (Top Stack, Right Controls, Bottom Tray/HUD)
            VStack(spacing: 0) {
                topChrome
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                if let toastMessage {
                    toastBanner(toastMessage)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer(minLength: 8)

                // Floating Re-center pill (when navigating & panned away), Joystick, and Right-side vertical controls
                HStack(alignment: .bottom) {
                    if session.isRouteActive && !isFollowing3D {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            isFollowing3D = true
                            snapCameraTo3D()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "location.north.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(WGPSTheme.mint)
                                Text(L10n.tr("map.action.recenter"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .wgpsGlass(.regular, in: Capsule())
                            .overlay(Capsule().stroke(WGPSTheme.mint.opacity(0.38), lineWidth: 1))
                            .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity))
                        .accessibilityLabel(L10n.tr("map.action.recenter_a11y"))
                    }

                    Spacer(minLength: 0)

                    if session.isJoystickActive && !session.isRouteActive && !isRouteChooserActive {
                        JoystickPad()
                            .padding(.trailing, 8)
                            .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                    }

                    rightVerticalControls
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

                // Bottom HUD (Route active) OR Live Route Chooser OR Fixed Teleport Tray
                Group {
                    if session.isRouteActive {
                        SimulationHUDView(isFollowing3D: $isFollowing3D) {
                            if isFollowing3D {
                                snapCameraTo3D()
                            }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if isRouteChooserActive {
                        RouteChooserOverlayView(
                            startName: chooserStart?.name,
                            destinationName: chooserDestination?.name,
                            canSaveRoute: chooserStart?.coordinate != nil && chooserDestination?.coordinate != nil,
                            options: chooserOptions,
                            selectedOptionID: selectedRouteOptionID,
                            isLoading: isLoadingChooserRoutes,
                            errorMessage: chooserErrorMessage,
                            useImperial: session.realism.useImperialUnits,
                            selectedMode: $chooserMode,
                            trafficStopsEnabled: Binding(
                                get: { chooserTrafficStopsEnabled },
                                set: { enabled in
                                    chooserUserEditedTrafficStops = true
                                    chooserTrafficStopsEnabled = enabled
                                }
                            ),
                            speedOverrideMPS: $chooserSpeedOverrideMPS,
                            savedBannerVisible: chooserSavedBannerVisible,
                            onSelectMode: { mode in
                                handleChooserModeChanged(mode)
                            },
                            onSelectOption: { option in
                                selectedRouteOptionID = option.id
                            },
                            onSwapEndpoints: {
                                swapChooserEndpoints()
                            },
                            onOpenMultiStopPlanner: {
                                openMultiStopPlannerFromChooser()
                            },
                            onSaveRoute: {
                                chooserSaveRouteName = suggestedChooserRouteName()
                                showChooserSaveAlert = true
                            },
                            onRetry: {
                                recalculateChooserRoutes()
                            },
                            onStartNavigation: { option in
                                startNavigationFromChooser(option)
                            },
                            onClose: {
                                exitRouteChooser()
                            }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        fixedTeleportTray
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: session.isRouteActive)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: isRouteChooserActive)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isFollowing3D)
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: isAimMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: session.isJoystickActive)
        .onAppear {
            session.startLocationUpdates()
            refreshClipboardPresence(readValue: false)
        }
        .onDisappear {
            chooserBuildTask?.cancel()
            chooserSavedFeedbackTask?.cancel()
            toastTask?.cancel()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                session.refreshVPNStatus()
                refreshClipboardPresence(readValue: false)
            }
        }
        .onChange(of: searchFocused) { _, focused in
            if focused {
                refreshClipboardPresence(readValue: true)
            }
        }
        .onChange(of: session.routeSnapshot) { _, snapshot in
            if isFollowing3D, let snap = snapshot {
                update3DCamera(coordinate: snap.coordinate.clCoordinate, heading: snap.bearingDegrees)
            }
        }
        .onChange(of: session.isRouteActive) { _, active in
            if active {
                isAimMode = false
                previewRoute = nil
                spoofedPlaceName = nil
                exitRouteChooser()
                isFollowing3D = true
                snapCameraTo3D()
            } else {
                isFollowing3D = false
                showStepsSheet = false
            }
        }
        .onChange(of: session.connectionState) { _, state in
            if state == .idle {
                spoofedPlaceName = nil
                session.startLocationUpdates()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            session.refreshVPNStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .wgpsImportGPX)) { note in
            guard let url = note.object as? URL else { return }
            handleIncomingGPX(url)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                session.refreshVPNStatus()
            }
        }
        .sheet(item: $routeSheetContext, onDismiss: {
            if !session.isRouteActive {
                previewRoute = nil
                if isRouteChooserActive,
                   chooserOptions.isEmpty,
                   chooserErrorMessage == nil,
                   chooserStart != nil,
                   chooserDestination != nil {
                    recalculateChooserRoutes()
                }
            }
        }) { ctx in
            RoutePlannerSheet(
                initialStart: ctx.start,
                initialDestination: ctx.destination,
                initialSavedRoute: ctx.savedRoute,
                initialImportedRoute: ctx.importedRoute,
                previewRoute: $previewRoute
            ) { route in
                exitRouteChooser()
                engage3DNavigationCamera(for: route)
            }
            .environmentObject(session)
            .environmentObject(pairing)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $chooserSearchTarget) { target in
            let anchor = session.effectiveAnchorCoordinate ?? mapCenterCoordinate
            let anchorLabel: String = {
                if session.isSpoofing {
                    return spoofedPlaceName ?? L10n.tr("map.target.current_spoof")
                }
                if session.lastRealCoordinate != nil {
                    return L10n.tr("map.target.current_location")
                }
                return L10n.tr("map.target.map_center")
            }()
            WaypointSearchSheet(
                title: target == .start ? L10n.tr("planner.choose_start_title") : L10n.tr("planner.choose_destination_title"),
                anchorCoordinate: anchor,
                anchorLabel: anchorLabel,
                favorites: session.favorites
            ) { name, coord in
                switch target {
                case .start:
                    chooserStart = (name: name, coordinate: coord)
                case .destination:
                    chooserDestination = (name: name, coordinate: coord)
                    selectedPin = coord
                    selectedPinName = name
                }
                chooserSearchTarget = nil
                recalculateChooserRoutes()
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showStepsSheet) {
            StepsListSheet(
                steps: session.activeRoute?.navigationSteps ?? [],
                currentStepIndex: session.activeNavigation?.currentStepIndex,
                distanceToCurrentManeuver: session.activeNavigation?.distanceToManeuver,
                destinationName: session.routeDestinationName,
                routeName: session.activeRoute?.name ?? "",
                totalDistance: session.activeRoute?.totalDistance ?? 0,
                remainingDistance: session.routeSnapshot?.remainingDistance,
                etaSeconds: session.routeSnapshot?.etaSeconds,
                useImperial: session.realism.useImperialUnits
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlacesSheet) {
            PlacesSheetView(
                onSelectPlace: { place in
                    exitRouteChooser()
                    isAimMode = false
                    selectedPin = place.coordinate
                    selectedPinName = place.name
                    panCamera(to: place.coordinate, spanMeters: 1000)
                    performTeleport(to: place.coordinate, name: place.name)
                },
                onRouteToPlace: { place in
                    enterRouteChooser(destinationName: place.name, destinationCoord: place.coordinate)
                },
                onSelectSavedRoute: { saved in
                    exitRouteChooser()
                    routeSheetContext = RouteSheetContext(savedRoute: saved)
                }
            )
            .environmentObject(session)
            .environmentObject(pairing)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
                .environmentObject(session)
                .environmentObject(pairing)
        }
        .alert(L10n.tr("planner.save_alert_title"), isPresented: $showChooserSaveAlert) {
            TextField(L10n.tr("planner.save_alert_placeholder"), text: $chooserSaveRouteName)
            Button(L10n.tr("common.cancel"), role: .cancel) {}
            Button(L10n.tr("common.save")) {
                commitChooserSaveRoute()
            }
        } message: {
            Text(L10n.tr("chooser.save_alert_message"))
        }
        .alert(L10n.tr("status.alert.connection_lost"), isPresented: Binding(
            get: { droppedReasonAlert != nil },
            set: { if !$0 { droppedReasonAlert = nil } }
        )) {
            if let retryCoord = session.simulated ?? activeTargetCoordinate {
                Button(L10n.tr("status.alert.retry_teleport")) {
                    droppedReasonAlert = nil
                    performTeleport(to: retryCoord, name: spoofedPlaceName ?? activeTargetName)
                }
            }
            Button(L10n.tr("settings.tunnel.open_vpn")) {
                droppedReasonAlert = nil
                LocalDevVPN.openOrInstall()
            }
            Button(L10n.tr("common.dismiss"), role: .cancel) {
                droppedReasonAlert = nil
            }
        } message: {
            Text(droppedReasonAlert ?? L10n.tr("status.alert.tunnel_disconnected"))
        }
    }

    // MARK: - Top Stack (Turn-by-Turn Banner OR Route Chooser Card OR Search Bar)

    @ViewBuilder
    private var topChrome: some View {
        if session.isRouteActive {
            VStack(spacing: 8) {
                TurnByTurnBannerView {
                    showStepsSheet = true
                }
                .transition(.move(edge: .top).combined(with: .opacity))

                if shouldShowConnectionChipDuringNavigation {
                    statusChip
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        } else if isRouteChooserActive {
            RouteChooserTopCard(
                startName: chooserStart?.name,
                destinationName: chooserDestination?.name,
                onTapStart: {
                    chooserSearchTarget = .start
                },
                onTapDestination: {
                    chooserSearchTarget = .destination
                }
            )
            .transition(.move(edge: .top).combined(with: .opacity))
        } else {
            VStack(spacing: 8) {
                searchBar

                if isSearchDropdownVisible {
                    searchDropdown
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 8) {
                        statusChip

                        if let clipCoord = clipboardCoordinate, searchText.isEmpty {
                            Button {
                                jumpToCoordinate(clipCoord)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.on.clipboard.fill")
                                        .font(.caption2.weight(.semibold))
                                    Text(L10n.tr("map.search.paste_coords"))
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(WGPSTheme.mintInk)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(WGPSTheme.mint))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                }
            }
        }
    }

    private var shouldShowConnectionChipDuringNavigation: Bool {
        switch session.connectionState {
        case .connecting, .reconnecting, .dropped:
            return true
        case .idle, .spoofing:
            return false
        }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(searchFocused ? WGPSTheme.mint : .secondary)

            TextField(L10n.tr("map.search.placeholder"), text: $searchText)
                .font(.subheadline)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
                .submitLabel(.search)
                .onChange(of: searchText) { _, newValue in
                    searchCompleter.query = newValue
                }
                .onSubmit {
                    if let coord = parsedSearchCoordinate {
                        jumpToCoordinate(coord)
                    } else if let first = searchCompleter.results.first {
                        selectSearchCompletion(first)
                    } else {
                        searchFocused = false
                    }
                }

            if searchText.isEmpty && !searchFocused && hasClipboardText && clipboardCoordinate == nil {
                Button {
                    pasteFromClipboardDirectly()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.caption2.weight(.semibold))
                        Text(L10n.tr("common.paste"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(WGPSTheme.mint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(WGPSTheme.mint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("map.search.paste_a11y"))
            }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchCompleter.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("map.search.clear_a11y"))
            }

            if searchFocused {
                Button(L10n.tr("common.done")) {
                    searchFocused = false
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WGPSTheme.mint)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var searchDropdown: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let coord = parsedSearchCoordinate {
                Button {
                    jumpToCoordinate(coord)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "scope")
                            .font(.body.weight(.bold))
                            .foregroundStyle(WGPSTheme.mintInk)
                            .frame(width: 30, height: 30)
                            .background(WGPSTheme.mint, in: Circle())

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("map.search.jump_to", CoordinateParser.formatDecimal(coord, precision: 5)))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(WGPSTheme.mint)
                            Text(CoordinateParser.formatCardinals(coord))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 8)

                        Image(systemName: "arrow.right.circle.fill")
                            .foregroundStyle(WGPSTheme.mint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(WGPSTheme.mint.opacity(0.10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !searchCompleter.results.isEmpty {
                    Divider().overlay(WGPSTheme.panelStroke)
                }
            }

            ForEach(Array(searchCompleter.results.prefix(5).enumerated()), id: \.offset) { idx, item in
                Button {
                    selectSearchCompletion(item)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if idx < min(4, searchCompleter.results.count - 1) {
                    Divider().overlay(WGPSTheme.panelStroke).padding(.leading, 48)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private var statusChip: some View {
        switch session.connectionState {
        case .idle:
            if !session.isVPNConnected {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    LocalDevVPN.openOrInstall()
                } label: {
                    statusChipLabel(
                        dotColor: WGPSTheme.amber,
                        text: L10n.tr("status.connect_vpn"),
                        trailingIcon: "lock.shield.fill",
                        trailingTint: WGPSTheme.amber
                    )
                }
                .buttonStyle(.plain)
            } else {
                statusChipLabel(
                    dotColor: WGPSTheme.statusMuted,
                    text: L10n.tr("status.real_location"),
                    trailingIcon: nil,
                    trailingTint: nil
                )
            }

        case .connecting:
            statusChipLabel(
                dotColor: WGPSTheme.amber,
                text: L10n.tr("status.connecting_tunnel"),
                trailingIcon: nil,
                trailingTint: nil
            )

        case .spoofing:
            let detail: String = {
                if let name = spoofedPlaceName, !name.isEmpty {
                    return name
                }
                if let sim = session.simulated {
                    return CoordinateParser.formatDecimal(sim.geoCoordinate, precision: 4)
                }
                return L10n.tr("common.active")
            }()

            Button {
                if let sim = session.simulated {
                    copyCoordinates(sim)
                }
            } label: {
                statusChipLabel(
                    dotColor: WGPSTheme.mint,
                    text: L10n.tr("status.spoofing_detail", detail),
                    trailingIcon: "doc.on.doc",
                    trailingTint: WGPSTheme.mint
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.tr("status.copy_spoofed_hint"))

        case .reconnecting(let attempt):
            statusChipLabel(
                dotColor: WGPSTheme.amber,
                text: L10n.tr("status.reconnecting_attempt", attempt),
                trailingIcon: nil,
                trailingTint: nil
            )

        case .dropped(let reason):
            Button {
                droppedReasonAlert = reason.isEmpty ? L10n.tr("status.alert.tunnel_dropped") : reason
            } label: {
                statusChipLabel(
                    dotColor: WGPSTheme.rose,
                    text: L10n.tr("status.connection_lost"),
                    trailingIcon: "exclamationmark.circle.fill",
                    trailingTint: WGPSTheme.rose
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func statusChipLabel(
        dotColor: Color,
        text: String,
        trailingIcon: String?,
        trailingTint: Color?
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
                .shadow(color: dotColor.opacity(0.75), radius: 4)

            Text(text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let trailingIcon {
                Image(systemName: trailingIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(trailingTint ?? .secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wgpsGlass(.clear, in: Capsule())
        .contentShape(Capsule())
    }

    // MARK: - Right-Side Vertical Glass Controls

    private var rightVerticalControls: some View {
        VStack(spacing: 4) {
            verticalControlButton(
                icon: isRouteChooserActive && !chooserOptions.isEmpty ? "viewfinder" : "location.fill",
                active: isFollowing3D,
                label: isRouteChooserActive && !chooserOptions.isEmpty
                    ? L10n.tr("map.control.fit_route_a11y")
                    : L10n.tr("map.control.center_a11y")
            ) {
                searchFocused = false
                if isRouteChooserActive && !chooserOptions.isEmpty {
                    frameCameraForRouteOptions(chooserOptions)
                } else {
                    centerOnActiveLocation()
                }
            }

            controlDivider

            verticalControlButton(
                icon: mapStyleIcon,
                active: mapStyleIndex != 0,
                label: L10n.tr("map.control.map_style_a11y")
            ) {
                mapStyleIndex = (mapStyleIndex + 1) % 3
                showToast(mapStyleLabel)
            }

            if !session.isRouteActive && !isRouteChooserActive {
                controlDivider

                verticalControlButton(
                    icon: "scope",
                    active: isAimMode,
                    label: isAimMode ? L10n.tr("map.control.exit_aim_a11y") : L10n.tr("map.control.enable_aim_a11y")
                ) {
                    toggleAimMode()
                }
            }

            if !isRouteChooserActive {
                controlDivider

                verticalControlButton(
                    icon: "point.topleft.down.to.point.bottomright.curvepath",
                    active: session.isRouteActive,
                    label: session.isRouteActive ? L10n.tr("map.control.route_planner_a11y") : L10n.tr("map.control.choose_route_a11y")
                ) {
                    searchFocused = false
                    if session.isRouteActive {
                        openRoutePlanner(destinationName: nil, destinationCoord: nil)
                    } else {
                        let dest = explicitDestinationCoordinate
                        enterRouteChooser(
                            destinationName: dest != nil ? activeTargetName : nil,
                            destinationCoord: dest
                        )
                    }
                }
            }

            if !session.isRouteActive && !isRouteChooserActive {
                controlDivider

                verticalControlButton(
                    icon: "dot.circle.and.hand.point.up.left.fill",
                    active: session.isJoystickActive,
                    label: session.isJoystickActive ? L10n.tr("map.control.hide_joystick_a11y") : L10n.tr("map.control.show_joystick_a11y")
                ) {
                    toggleJoystick()
                }
            }
        }
        .padding(5)
        .wgpsGlass(.regular, in: Capsule())
        .contentShape(Capsule())
    }

    private func verticalControlButton(
        icon: String,
        active: Bool,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? WGPSTheme.mintInk : .primary)
                .frame(width: 40, height: 40)
                .background(Circle().fill(active ? WGPSTheme.mint : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var controlDivider: some View {
        Rectangle()
            .fill(WGPSTheme.panelStroke)
            .frame(width: 24, height: 1)
    }

    // MARK: - Bottom Fixed Teleport Tray

    private var fixedTeleportTray: some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        let targetCoord = activeTargetCoordinate
        let isStarred = targetCoord.map { session.isFavorite($0) } ?? false

        return VStack(spacing: 12) {
            // Selected Pin / Active Spoof Summary Row
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((isAimMode ? WGPSTheme.amber : WGPSTheme.mint).opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: isAimMode ? "scope" : (session.isSpoofing && selectedPin == nil ? "location.north.circle.fill" : "mappin.circle.fill"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isAimMode ? WGPSTheme.amber : WGPSTheme.mint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(activeTargetName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let coord = targetCoord {
                        Button {
                            copyCoordinates(coord)
                        } label: {
                            HStack(spacing: 4) {
                                Text(CoordinateParser.formatDecimal(coord.geoCoordinate, precision: 5))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(WGPSTheme.mint.opacity(0.8))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.tr("map.action.copy_coords_a11y"))
                    } else {
                        Text(L10n.tr("map.target.empty_hint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 6)

                if let coord = targetCoord {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        session.toggleFavorite(name: activeTargetName, coordinate: coord)
                    } label: {
                        Image(systemName: isStarred ? "star.fill" : "star")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(isStarred ? WGPSTheme.amber : .secondary)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(WGPSTheme.controlFill))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isStarred ? L10n.tr("map.action.remove_favorite_a11y") : L10n.tr("map.action.save_favorite_a11y"))
                }
            }

            // Primary Action Row
            HStack(spacing: 8) {
                trayUtilityIcon("bookmark.fill", label: L10n.tr("map.action.places_a11y")) {
                    showPlacesSheet = true
                }

                trayUtilityIcon("gearshape.fill", label: L10n.tr("map.action.settings_a11y")) {
                    showSettingsSheet = true
                }

                if shouldShowMoveHere, let coord = targetCoord {
                    // Seamless Move WITHOUT stopping or leaking real GPS!
                    Button {
                        performTeleport(to: coord, name: activeTargetName)
                    } label: {
                        Label(L10n.tr("map.action.move_here"), systemImage: "location.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(WGPSTheme.mintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.mint))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        session.stop()
                    } label: {
                        Text(L10n.tr("common.stop"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.rose))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else if session.isSpoofing {
                    Button {
                        let dest = explicitDestinationCoordinate
                        enterRouteChooser(
                            destinationName: dest != nil ? activeTargetName : nil,
                            destinationCoord: dest
                        )
                    } label: {
                        Label(L10n.tr("map.action.route_here"), systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.controlFill))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        session.stop()
                    } label: {
                        Text(L10n.tr("common.stop"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.rose))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        if let coord = targetCoord {
                            performTeleport(to: coord, name: activeTargetName)
                        } else {
                            toggleAimMode()
                            showToast(L10n.tr("map.toast.aim_hint"))
                        }
                    } label: {
                        Label(L10n.tr("map.action.teleport_here"), systemImage: "location.north.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .foregroundStyle(WGPSTheme.mintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.mint))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.connectionState == .connecting)

                    Button {
                        enterRouteChooser(
                            destinationName: targetCoord != nil ? activeTargetName : nil,
                            destinationCoord: targetCoord
                        )
                    } label: {
                        Label(L10n.tr("map.action.route_here"), systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.controlFill))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Secondary Route button when both Move here + Stop occupy primary row
            if shouldShowMoveHere, let coord = targetCoord {
                Button {
                    enterRouteChooser(destinationName: activeTargetName, destinationCoord: coord)
                } label: {
                    Label(L10n.tr("map.action.route_from_spoof"), systemImage: "arrow.triangle.turn.up.right.diamond")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WGPSTheme.mint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(WGPSTheme.mint.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .wgpsGlass(.regular, in: shape)
        .contentShape(shape)
    }

    private func trayUtilityIcon(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 42, height: 42)
                .background(Circle().fill(WGPSTheme.controlFill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Map Markers & Overlays

    @ViewBuilder
    private func junctionMarker(for event: RouteEvent) -> some View {
        let isStopped: Bool = {
            guard let snap = session.routeSnapshot else { return false }
            return snap.activeEventId == event.id && snap.phase.isStoppedAtLight
        }()
        let isPassed = session.routeSnapshot?.passedEventIds.contains(event.id) ?? false
        let color: Color = isStopped ? WGPSTheme.junctionStopped : (isPassed ? WGPSTheme.junctionPassed : WGPSTheme.junctionUpcoming)

        ZStack {
            if isStopped {
                Circle()
                    .fill(WGPSTheme.junctionStopped.opacity(0.30))
                    .frame(width: 24, height: 24)
            }
            Circle()
                .fill(color)
                .frame(width: isStopped ? 12 : 9, height: isStopped ? 12 : 9)
                .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1.5))
        }
    }

    private var routeStartMarker: some View {
        ZStack {
            Circle()
                .fill(WGPSTheme.mint.opacity(0.28))
                .frame(width: 24, height: 24)
            Circle()
                .fill(WGPSTheme.mint)
                .frame(width: 12, height: 12)
                .overlay(Circle().stroke(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
        }
    }

    private func routeETAPill(for option: RouteOption, isSelected: Bool) -> some View {
        let etaSec = RouteChooserEstimate.durationSeconds(
            for: option,
            mode: chooserMode,
            speedOverrideMPS: chooserSpeedOverrideMPS
        )
        let labelText = L10n.formatETA(etaSec)

        return Button {
            suppressNextMapTap = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            selectedRouteOptionID = option.id
            clearMapTapSuppressionSoon(0.08)
        } label: {
            Text(labelText)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(isSelected ? WGPSTheme.mintInk : .primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background {
                    if isSelected {
                        Capsule().fill(WGPSTheme.mint)
                    } else {
                        Capsule()
                            .fill(WGPSTheme.surface)
                            .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 1))
                    }
                }
                .shadow(color: .black.opacity(0.42), radius: 5, y: 2)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isSelected
                ? L10n.tr("chooser.eta_pill_selected_a11y", option.localizedTitle, labelText)
                : L10n.tr("chooser.eta_pill_unselected_a11y", option.localizedTitle, labelText)
        )
    }

    private var destinationMarker: some View {
        ZStack {
            Circle()
                .fill(WGPSTheme.rose.opacity(0.24))
                .frame(width: 30, height: 30)
            Image(systemName: "flag.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, WGPSTheme.rose)
                .font(.system(size: 24))
                .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
        }
    }

    private func toastBanner(_ message: String) -> some View {
        Text(message)
            .font(.caption.weight(.semibold))
            .foregroundStyle(WGPSTheme.mintInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(WGPSTheme.mint))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func dropPin(at coordinate: CLLocationCoordinate2D, name: String?) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        selectedPin = coordinate
        selectedPinName = name
        pinSelected = false
        if name == nil {
            reverseGeocodePin(coordinate, debounced: false)
        }
    }

    private func jumpToCoordinate(_ coord: GeoCoordinate) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let clCoord = coord.clCoordinate
        isAimMode = false
        selectedPin = clCoord
        selectedPinName = nil
        pinSelected = false
        searchText = ""
        searchCompleter.query = ""
        searchFocused = false
        panCamera(to: clCoord, spanMeters: 1000)
        reverseGeocodePin(clCoord, debounced: false)
    }

    private func selectSearchCompletion(_ completion: MKLocalSearchCompletion) {
        Task {
            let request = MKLocalSearch.Request(completion: completion)
            if let response = try? await MKLocalSearch(request: request).start(),
               let item = response.mapItems.first {
                let coord = item.placemark.coordinate
                let title = item.name ?? completion.title
                await MainActor.run {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    isAimMode = false
                    selectedPin = coord
                    selectedPinName = title
                    pinSelected = false
                    searchText = ""
                    searchCompleter.query = ""
                    searchFocused = false
                    panCamera(to: coord, spanMeters: 1100)
                    // Never auto-add to Favorites on search selection!
                }
            }
        }
    }

    private func performTeleport(to coordinate: CLLocationCoordinate2D, name: String) {
        guard pairing.hasPairingFile else {
            session.lastErrorMessage = L10n.tr("error.pairing_required_teleport")
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        spoofedPlaceName = name
        session.teleport(to: coordinate, name: name, pairingPath: pairing.pairingPath)
        if isAimMode {
            selectedPin = coordinate
            selectedPinName = name
        }
    }

    private func toggleAimMode() {
        if isAimMode {
            // Leave dropped pin at the aimed point when exiting Aim Mode
            if let aimed = aimCoordinate {
                selectedPin = aimed
                selectedPinName = aimPlaceName
            }
            isAimMode = false
        } else {
            isAimMode = true
            pinSelected = false
            aimCoordinate = mapCenterCoordinate
            reverseGeocodeAim(mapCenterCoordinate)
        }
    }

    private func toggleJoystick() {
        if session.isJoystickActive {
            session.stopJoystick()
        } else {
            guard pairing.hasPairingFile else {
                session.lastErrorMessage = L10n.tr("error.pairing_required_joystick")
                return
            }
            session.startJoystick(pairingPath: pairing.pairingPath)
        }
    }

    private func openRoutePlanner(destinationName: String?, destinationCoord: CLLocationCoordinate2D?) {
        let startTuple: (name: String, coordinate: CLLocationCoordinate2D)? = session.effectiveAnchorCoordinate.map { anchor in
            let label = session.isSpoofing ? (spoofedPlaceName ?? L10n.tr("map.target.current_spoof")) : L10n.tr("map.target.current_location")
            return (label, anchor)
        }
        let destTuple: (name: String, coordinate: CLLocationCoordinate2D)? = destinationCoord.map { coord in
            let label = (destinationName?.isEmpty == false)
                ? destinationName!
                : CoordinateParser.formatDecimal(coord.geoCoordinate, precision: 5)
            return (label, coord)
        }
        routeSheetContext = RouteSheetContext(start: startTuple, destination: destTuple)
    }

    // MARK: - Live Google Maps-Style Route Chooser Actions

    private func enterRouteChooser(destinationName: String?, destinationCoord: CLLocationCoordinate2D?) {
        searchFocused = false
        isAimMode = false
        pinSelected = false
        previewRoute = nil

        chooserMode = session.travelMode
        chooserSpeedOverrideMPS = session.speedOverrideMPS
        chooserTrafficStopsEnabled = session.realism.trafficStopsEnabled
        chooserUserEditedTrafficStops = false
        chooserSavedBannerVisible = false
        chooserErrorMessage = nil

        let resolvedDest: (name: String, coordinate: CLLocationCoordinate2D)? = destinationCoord.map { coord in
            let trimmed = destinationName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = trimmed.isEmpty
                ? CoordinateParser.formatDecimal(coord.geoCoordinate, precision: 5)
                : trimmed
            return (name: label, coordinate: coord)
        }

        if let anchor = session.effectiveAnchorCoordinate {
            let startLabel = session.isSpoofing ? (spoofedPlaceName ?? L10n.tr("map.target.current_spoof")) : L10n.tr("map.target.current_location")
            chooserStart = (name: startLabel, coordinate: anchor)
            if let dest = resolvedDest,
               anchor.geoCoordinate.distance(to: dest.coordinate.geoCoordinate) < 5.0 {
                // Already anchored at this pin (e.g. immediately after teleporting here); open ready to pick a destination.
                chooserDestination = nil
            } else {
                chooserDestination = resolvedDest
            }
        } else if let dest = resolvedDest,
                  mapCenterCoordinate.geoCoordinate.distance(to: dest.coordinate.geoCoordinate) < 5.0 {
            // Avoid collapsing Start & Destination onto the exact same map center when no GPS anchor exists yet.
            chooserStart = nil
            chooserDestination = resolvedDest
        } else {
            chooserStart = (name: L10n.tr("map.target.map_center"), coordinate: mapCenterCoordinate)
            chooserDestination = resolvedDest
        }

        isRouteChooserActive = true

        if chooserStart != nil && chooserDestination != nil {
            recalculateChooserRoutes()
        } else {
            chooserBuildTask?.cancel()
            chooserBuildTask = nil
            chooserOptions = []
            selectedRouteOptionID = nil
            isLoadingChooserRoutes = false
            chooserErrorMessage = nil
        }
    }

    private func exitRouteChooser() {
        chooserBuildTask?.cancel()
        chooserBuildTask = nil
        chooserBuildGeneration &+= 1
        isRouteChooserActive = false
        isLoadingChooserRoutes = false
        chooserOptions = []
        selectedRouteOptionID = nil
        chooserErrorMessage = nil
        chooserSearchTarget = nil
    }

    private func handleChooserModeChanged(_ newMode: TravelMode) {
        chooserMode = newMode
        chooserSpeedOverrideMPS = nil
        if !chooserUserEditedTrafficStops {
            chooserTrafficStopsEnabled = newMode.defaultTrafficStopsEnabled
        }
        recalculateChooserRoutes()
    }

    private func swapChooserEndpoints() {
        let previousStart = chooserStart
        chooserStart = chooserDestination
        chooserDestination = previousStart
        recalculateChooserRoutes()
    }

    private func pickChooserDestinationFromMap(_ coordinate: CLLocationCoordinate2D) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let fallbackLabel = CoordinateParser.formatDecimal(coordinate.geoCoordinate, precision: 5)
        chooserDestination = (name: fallbackLabel, coordinate: coordinate)
        selectedPin = coordinate
        selectedPinName = fallbackLabel
        recalculateChooserRoutes()

        geocoder.lookup(coordinate: coordinate, delayMs: 0) { label in
            guard let label, isRouteChooserActive,
                  let currentDest = chooserDestination,
                  currentDest.coordinate.geoCoordinate.distance(to: coordinate.geoCoordinate) < 15 else {
                return
            }
            chooserDestination = (name: label, coordinate: currentDest.coordinate)
            selectedPinName = label
        }
    }

    private func recalculateChooserRoutes() {
        chooserBuildTask?.cancel()
        chooserBuildTask = nil
        chooserBuildGeneration &+= 1
        let generation = chooserBuildGeneration

        guard let startCoord = chooserStart?.coordinate,
              let destCoord = chooserDestination?.coordinate else {
            isLoadingChooserRoutes = false
            chooserOptions = []
            selectedRouteOptionID = nil
            chooserErrorMessage = nil
            return
        }

        let requestedMode = chooserMode
        chooserOptions = []
        selectedRouteOptionID = nil
        chooserErrorMessage = nil
        isLoadingChooserRoutes = true

        chooserBuildTask = Task {
            do {
                let options = try await RouteBuilder.buildRoadSnappedAlternatives(
                    waypoints: [startCoord, destCoord],
                    mode: requestedMode,
                    maxAlternatives: 3
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard generation == chooserBuildGeneration, isRouteChooserActive else { return }
                    chooserOptions = options
                    selectedRouteOptionID = options.first?.id
                    isLoadingChooserRoutes = false
                    chooserErrorMessage = nil
                    frameCameraForRouteOptions(options)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard generation == chooserBuildGeneration, isRouteChooserActive else { return }
                    chooserOptions = []
                    selectedRouteOptionID = nil
                    isLoadingChooserRoutes = false
                    chooserErrorMessage = L10n.localizedErrorMessage(for: error)
                }
            }
        }
    }

    private func openMultiStopPlannerFromChooser() {
        chooserBuildTask?.cancel()
        chooserBuildTask = nil
        isLoadingChooserRoutes = false
        routeSheetContext = RouteSheetContext(
            start: chooserStart,
            destination: chooserDestination
        )
    }

    private func startNavigationFromChooser(_ option: RouteOption) {
        guard option.route.coordinates.count >= 2 else { return }
        guard pairing.hasPairingFile else {
            session.lastErrorMessage = L10n.tr("error.pairing_required_route")
            return
        }

        let modeToStart = chooserMode
        if session.travelMode != modeToStart {
            session.switchTravelMode(modeToStart)
        }
        if chooserUserEditedTrafficStops || session.realism.trafficStopsEnabled != chooserTrafficStopsEnabled {
            var updatedRealism = session.realism
            updatedRealism.trafficStopsEnabled = chooserTrafficStopsEnabled
            session.updateRealism(updatedRealism)
        }
        session.setSpeedOverride(mps: chooserSpeedOverrideMPS)

        let rawDest = chooserDestination?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDest = (rawDest?.isEmpty == false) ? rawDest : nil

        exitRouteChooser()
        session.startRoute(
            option.route,
            mode: modeToStart,
            destinationName: resolvedDest,
            pairingPath: pairing.pairingPath
        )
        engage3DNavigationCamera(for: option.route)
    }

    private func suggestedChooserRouteName() -> String {
        let start = chooserStart?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dest = chooserDestination?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !start.isEmpty && !dest.isEmpty {
            return "\(start) → \(dest)"
        }
        if !dest.isEmpty {
            return L10n.tr("planner.route_to", dest)
        }
        return L10n.tr("planner.wgps_mode_route", chooserMode.localizedName)
    }

    private func commitChooserSaveRoute() {
        guard let start = chooserStart, let dest = chooserDestination else { return }
        let startLabel = start.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let destLabel = dest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedWaypoints = [
            SavedWaypoint(
                name: startLabel.isEmpty ? CoordinateParser.formatDecimal(start.coordinate.geoCoordinate, precision: 4) : startLabel,
                coordinate: start.coordinate
            ),
            SavedWaypoint(
                name: destLabel.isEmpty ? CoordinateParser.formatDecimal(dest.coordinate.geoCoordinate, precision: 4) : destLabel,
                coordinate: dest.coordinate
            )
        ]
        let trimmedName = chooserSaveRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        session.saveRoute(
            name: trimmedName.isEmpty ? suggestedChooserRouteName() : trimmedName,
            waypoints: savedWaypoints,
            mode: chooserMode
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        chooserSavedBannerVisible = true
        chooserSavedFeedbackTask?.cancel()
        chooserSavedFeedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            chooserSavedBannerVisible = false
        }
    }

    private func handleIncomingGPX(_ url: URL) {
        do {
            let track = try RouteBuilder.parseGPX(from: url)
            let clCoords = track.coordinates.map(\.clCoordinate)
            guard clCoords.count >= 2 else {
                session.lastErrorMessage = L10n.tr("error.gpx_min_points")
                return
            }
            let route = RouteBuilder.buildCustomRoute(coordinates: clCoords)
            let title = track.name ?? url.deletingPathExtension().lastPathComponent
            exitRouteChooser()
            if let first = clCoords.first {
                panCamera(to: first, spanMeters: 1600)
            }
            previewRoute = route
            routeSheetContext = RouteSheetContext(importedRoute: (title, route))
        } catch {
            session.lastErrorMessage = L10n.localizedErrorMessage(for: error)
        }
    }

    // MARK: - Camera Helpers

    private func centerOnActiveLocation() {
        if session.isRouteActive,
           let activeCoord = session.routeSnapshot?.coordinate.clCoordinate ?? session.simulated {
            if isFollowing3D {
                snapCameraTo3D()
            } else {
                panCamera(to: activeCoord, spanMeters: 750)
            }
            return
        }
        if let sim = session.simulated {
            panCamera(to: sim, spanMeters: 900)
        } else if let real = session.lastRealCoordinate {
            panCamera(to: real, spanMeters: 900)
        } else {
            withAnimation(.easeInOut(duration: 0.35)) {
                position = .userLocation(
                    followsHeading: false,
                    fallback: .region(MKCoordinateRegion(
                        center: mapCenterCoordinate,
                        latitudinalMeters: 1800,
                        longitudinalMeters: 1800
                    ))
                )
            }
        }
    }

    private func panCamera(to coordinate: CLLocationCoordinate2D, spanMeters: CLLocationDistance) {
        withAnimation(.easeInOut(duration: 0.38)) {
            position = .region(MKCoordinateRegion(
                center: coordinate,
                latitudinalMeters: spanMeters,
                longitudinalMeters: spanMeters
            ))
        }
    }

    private func snapCameraTo3D() {
        if let snap = session.routeSnapshot {
            update3DCamera(coordinate: snap.coordinate.clCoordinate, heading: snap.bearingDegrees)
        } else if let sim = session.simulated {
            update3DCamera(coordinate: sim, heading: session.simulatedHeading)
        }
    }

    private func engage3DNavigationCamera(for route: SimulatedRoute) {
        isFollowing3D = true
        if let snap = session.routeSnapshot {
            update3DCamera(coordinate: snap.coordinate.clCoordinate, heading: snap.bearingDegrees)
        } else if let first = route.coordinates.first?.clCoordinate {
            let heading: Double = {
                if route.coordinates.count >= 2 {
                    return route.coordinates[0].bearing(to: route.coordinates[1])
                }
                return session.simulatedHeading
            }()
            update3DCamera(coordinate: first, heading: heading)
        }
    }

    private func frameCameraForRouteOptions(_ options: [RouteOption]) {
        var minX = Double.greatestFiniteMagnitude
        var minY = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var hasPoint = false

        for option in options {
            for coord in option.route.coordinates {
                let point = MKMapPoint(coord.clCoordinate)
                minX = min(minX, point.x)
                minY = min(minY, point.y)
                maxX = max(maxX, point.x)
                maxY = max(maxY, point.y)
                hasPoint = true
            }
        }
        guard hasPoint else { return }

        let rawWidth = max(maxX - minX, 2500.0)
        let rawHeight = max(maxY - minY, 2500.0)
        let paddedWidth = rawWidth * 1.45
        let paddedHeight = rawHeight * 1.75
        let centerX = (minX + maxX) * 0.5
        // Offset camera center slightly south so routes sit centered in the visible window above the bottom chooser sheet.
        let centerY = (minY + maxY) * 0.5 + paddedHeight * 0.08
        let rect = MKMapRect(
            x: centerX - paddedWidth * 0.5,
            y: centerY - paddedHeight * 0.5,
            width: paddedWidth,
            height: paddedHeight
        )
        let clamped = rect.intersection(.world)
        let targetRect = (!clamped.isNull && !clamped.isEmpty) ? clamped : rect
        withAnimation(.easeInOut(duration: 0.45)) {
            position = .rect(targetRect)
        }
    }

    private func update3DCamera(coordinate: CLLocationCoordinate2D, heading: Double) {
        let distance: CLLocationDistance = {
            switch session.travelMode {
            case .walk: return 240
            case .jog: return 320
            case .cycle: return 420
            case .drive: return 560
            }
        }()
        withAnimation(.easeInOut(duration: 0.32)) {
            position = .camera(MapCamera(
                centerCoordinate: coordinate,
                distance: distance,
                heading: heading,
                pitch: 52
            ))
        }
    }

    private func traveledCoordinates(for route: SimulatedRoute, snapshot: RouteSnapshot) -> [CLLocationCoordinate2D] {
        guard !route.coordinates.isEmpty else { return [] }
        let clampedEnd = min(max(0, snapshot.traveledPolylineIndex), route.coordinates.count - 1)
        var coords = route.coordinates[0...clampedEnd].map(\.clCoordinate)
        coords.append(snapshot.rawRoadCoordinate.clCoordinate)
        return coords
    }

    // MARK: - Clipboard, Copy & Geocoding Helpers

    private func copyCoordinates(_ coordinate: CLLocationCoordinate2D) {
        let text = CoordinateParser.formatDecimal(coordinate.geoCoordinate, precision: 5)
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        clipboardCoordinate = nil
        lastClipboardChangeCount = UIPasteboard.general.changeCount
        hasClipboardText = false
        showToast(L10n.tr("common.copied"))
    }

    private func refreshClipboardPresence(readValue: Bool) {
        let board = UIPasteboard.general
        let hasText = board.hasStrings || board.hasURLs
        if !hasText {
            hasClipboardText = false
            clipboardCoordinate = nil
            return
        }
        // Keep self-copied coordinates suppressed until external clipboard content changes.
        if board.changeCount == lastClipboardChangeCount {
            if clipboardCoordinate == nil {
                hasClipboardText = false
            }
            return
        }
        hasClipboardText = true
        guard readValue else { return }
        lastClipboardChangeCount = board.changeCount
        let candidate = board.string ?? board.url?.absoluteString ?? ""
        clipboardCoordinate = CoordinateParser.parse(candidate)
    }

    private func pasteFromClipboardDirectly() {
        let board = UIPasteboard.general
        lastClipboardChangeCount = board.changeCount
        let candidate = board.string ?? board.url?.absoluteString ?? ""
        if let parsed = CoordinateParser.parse(candidate) {
            clipboardCoordinate = nil
            hasClipboardText = false
            jumpToCoordinate(parsed)
        } else {
            clipboardCoordinate = nil
            showToast(L10n.tr("map.search.no_coords_clipboard"))
        }
    }

    private func reverseGeocodePin(_ coordinate: CLLocationCoordinate2D, debounced: Bool) {
        geocoder.lookup(coordinate: coordinate, delayMs: debounced ? 320 : 0) { label in
            if let label, let current = selectedPin,
               current.geoCoordinate.distance(to: coordinate.geoCoordinate) < 15 {
                selectedPinName = label
            }
        }
    }

    private func reverseGeocodeAim(_ coordinate: CLLocationCoordinate2D) {
        geocoder.lookup(coordinate: coordinate, delayMs: 350) { label in
            if isAimMode, let label {
                aimPlaceName = label
            }
        }
    }

    private func clearMapTapSuppressionSoon(_ delaySeconds: TimeInterval) {
        Task {
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            suppressNextMapTap = false
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }
}

// MARK: - Pulsing Directional Spoof Beacon

private struct SpoofBeaconAnnotation: View {
    let headingDegrees: Double
    let isMoving: Bool
    let isStoppedAtLight: Bool

    @State private var pulse = false

    private var beaconColor: Color {
        isStoppedAtLight ? WGPSTheme.rose : WGPSTheme.mint
    }

    var body: some View {
        let _ = appLanguageRaw
        ZStack {
            Circle()
                .fill(beaconColor.opacity(0.24))
                .frame(width: pulse ? 54 : 34, height: pulse ? 54 : 34)
                .opacity(pulse ? 0.15 : 0.7)

            // Directional heading pointer
            Image(systemName: "location.north.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(beaconColor)
                .offset(y: -17)
                .rotationEffect(.degrees(headingDegrees))
                .opacity(isMoving ? 1.0 : 0.72)

            Circle()
                .fill(beaconColor)
                .frame(width: 15, height: 15)
                .overlay(Circle().stroke(.white, lineWidth: 2.5))
                .shadow(color: beaconColor.opacity(0.65), radius: 6)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

// MARK: - Mirrage Center-Pin Aim Reticle

private struct AimReticleOverlay: View {
    let coordinate: CLLocationCoordinate2D

    var body: some View {
        let _ = appLanguageRaw
        ZStack {
            Circle()
                .stroke(WGPSTheme.mint.opacity(0.75), lineWidth: 2)
                .frame(width: 34, height: 34)

            // Crosshair ticks
            Rectangle()
                .fill(WGPSTheme.mint.opacity(0.8))
                .frame(width: 1.5, height: 10)
                .offset(y: -21)
            Rectangle()
                .fill(WGPSTheme.mint.opacity(0.8))
                .frame(width: 1.5, height: 10)
                .offset(y: 21)
            Rectangle()
                .fill(WGPSTheme.mint.opacity(0.8))
                .frame(width: 10, height: 1.5)
                .offset(x: -21)
            Rectangle()
                .fill(WGPSTheme.mint.opacity(0.8))
                .frame(width: 10, height: 1.5)
                .offset(x: 21)

            Circle()
                .fill(WGPSTheme.mint)
                .frame(width: 6, height: 6)
                .shadow(color: WGPSTheme.mint.opacity(0.8), radius: 4)
        }
        .overlay(alignment: .top) {
            Text(CoordinateParser.formatDecimal(coordinate.geoCoordinate, precision: 5))
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(WGPSTheme.mint)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .wgpsGlass(.regular, in: Capsule())
                .fixedSize()
                .offset(y: -40)
        }
    }
}

// MARK: - Debounced Reverse Geocoder with Spatial Cache

@MainActor
private final class ReverseGeocoder: ObservableObject {
    private let geocoder = CLGeocoder()
    private var pendingTask: Task<Void, Never>?
    private var cache: [String: String] = [:]

    func lookup(coordinate: CLLocationCoordinate2D, delayMs: UInt64, completion: @escaping (String?) -> Void) {
        let key = cacheKey(for: coordinate)
        if let cached = cache[key] {
            completion(cached)
            return
        }

        pendingTask?.cancel()
        pendingTask = Task {
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            guard !Task.isCancelled else { return }

            let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            geocoder.cancelGeocode()
            let placemarks = try? await geocoder.reverseGeocodeLocation(location)
            guard !Task.isCancelled else { return }

            let label = placemarks?.first.flatMap(Self.formatPlacemark)
            if let label {
                if cache.count > 120 {
                    cache.removeAll(keepingCapacity: true)
                }
                cache[key] = label
            }
            completion(label)
        }
    }

    private func cacheKey(for coord: CLLocationCoordinate2D) -> String {
        // ~25m spatial grid key so tiny pans hit cache instead of spamming CLGeocoder.
        let latBucket = Int((coord.latitude * 4000.0).rounded())
        let lonBucket = Int((coord.longitude * 4000.0).rounded())
        return "\(latBucket):\(lonBucket)"
    }

    private static func formatPlacemark(_ placemark: CLPlacemark) -> String? {
        let primary = [placemark.name, placemark.thoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        let locality = [placemark.locality, placemark.administrativeArea]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        switch (primary, locality) {
        case let (p?, l?) where p != l:
            return "\(p), \(l)"
        case let (p?, _):
            return p
        case let (_, l?):
            return l
        default:
            return placemark.country
        }
    }
}

// MARK: - Place Search Completer

@MainActor
final class PlaceSearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var results: [MKLocalSearchCompletion] = []
    private let completer = MKLocalSearchCompleter()

    var query: String = "" {
        didSet {
            completer.queryFragment = query
        }
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results
        Task { @MainActor in
            self.results = items
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.results = []
        }
    }
}

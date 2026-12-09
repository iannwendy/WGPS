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

    // Route preview & modal presentation
    @State private var previewRoute: SimulatedRoute?
    @State private var routeSheetContext: RouteSheetContext?
    @State private var showPlacesSheet = false
    @State private var showSettingsSheet = false
    @State private var droppedReasonAlert: String?

    // Transient feedback toast
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?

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
        case 1: return "Hybrid Map"
        case 2: return "Satellite Map"
        default: return "Standard Map"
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
            return aimPlaceName ?? "Aimed location"
        }
        if selectedPin != nil {
            return selectedPinName ?? "Dropped pin"
        }
        if session.simulated != nil {
            return spoofedPlaceName ?? "Spoofed location"
        }
        return "Tap map to pick a spot"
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

    var body: some View {
        ZStack {
            // MARK: - Full-Bleed MapKit Layer
            MapReader { proxy in
                Map(position: $position) {
                    UserAnnotation()

                    // Active or Preview Road-Snapped Route
                    if let route = displayedRoute, route.coordinates.count > 1 {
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

                    // Dropped Target Pin (hidden during Aim Mode and active routes)
                    if !isAimMode, !session.isRouteActive, let pin = selectedPin {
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
                    pinSelected = false
                    if let coord = proxy.convert(point, from: GlobalCoordinateSpace.global) {
                        dropPin(at: coord, name: nil)
                    }
                }
            }
            .background(WGPSTheme.background.ignoresSafeArea())

            // MARK: - Center-Pin Aim Mode Reticle
            if isAimMode && !session.isRouteActive {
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

                // Right-side vertical controls (and floating joystick when active)
                HStack(alignment: .bottom) {
                    Spacer(minLength: 0)

                    if session.isJoystickActive && !session.isRouteActive {
                        JoystickPad()
                            .padding(.trailing, 8)
                            .transition(.scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                    }

                    rightVerticalControls
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)

                // Bottom HUD (Route active) OR Fixed Teleport Tray
                Group {
                    if session.isRouteActive {
                        SimulationHUDView(isFollowing3D: $isFollowing3D) {
                            if isFollowing3D {
                                snapCameraTo3D()
                            }
                        }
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
        .animation(.spring(response: 0.30, dampingFraction: 0.82), value: isAimMode)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: session.isJoystickActive)
        .onAppear {
            session.startLocationUpdates()
            refreshClipboardPresence(readValue: false)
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
            } else {
                isFollowing3D = false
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
            }
        }) { ctx in
            RoutePlannerSheet(
                initialStart: ctx.start,
                initialDestination: ctx.destination,
                initialSavedRoute: ctx.savedRoute,
                initialImportedRoute: ctx.importedRoute,
                previewRoute: $previewRoute
            ) { route in
                focusCameraOnRouteStart(route)
            }
            .environmentObject(session)
            .environmentObject(pairing)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlacesSheet) {
            PlacesSheetView(
                onSelectPlace: { place in
                    isAimMode = false
                    selectedPin = place.coordinate
                    selectedPinName = place.name
                    panCamera(to: place.coordinate, spanMeters: 1000)
                    performTeleport(to: place.coordinate, name: place.name)
                },
                onRouteToPlace: { place in
                    openRoutePlanner(destinationName: place.name, destinationCoord: place.coordinate)
                },
                onSelectSavedRoute: { saved in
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
        .alert("Connection Lost", isPresented: Binding(
            get: { droppedReasonAlert != nil },
            set: { if !$0 { droppedReasonAlert = nil } }
        )) {
            if let retryCoord = session.simulated ?? activeTargetCoordinate {
                Button("Retry Teleport") {
                    droppedReasonAlert = nil
                    performTeleport(to: retryCoord, name: spoofedPlaceName ?? activeTargetName)
                }
            }
            Button("Open LocalDevVPN") {
                droppedReasonAlert = nil
                LocalDevVPN.openOrInstall()
            }
            Button("Dismiss", role: .cancel) {
                droppedReasonAlert = nil
            }
        } message: {
            Text(droppedReasonAlert ?? "The developer tunnel disconnected.")
        }
    }

    // MARK: - Top Stack (Search Bar + Paste Chip + Status Chip)

    private var topChrome: some View {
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
                                Text("Paste coords")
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

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(searchFocused ? WGPSTheme.mint : .secondary)

            TextField("Search places or enter lat, lon", text: $searchText)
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
                        Text("Paste")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(WGPSTheme.mint)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(WGPSTheme.mint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Paste coordinates from clipboard")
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
                .accessibilityLabel("Clear search")
            }

            if searchFocused {
                Button("Done") {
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
                            Text("Jump to \(CoordinateParser.formatDecimal(coord, precision: 5))")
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
                        text: "Connect LocalDevVPN",
                        trailingIcon: "lock.shield.fill",
                        trailingTint: WGPSTheme.amber
                    )
                }
                .buttonStyle(.plain)
            } else {
                statusChipLabel(
                    dotColor: WGPSTheme.statusMuted,
                    text: "Real location",
                    trailingIcon: nil,
                    trailingTint: nil
                )
            }

        case .connecting:
            statusChipLabel(
                dotColor: WGPSTheme.amber,
                text: "Connecting tunnel…",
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
                return "Active"
            }()

            Button {
                if let sim = session.simulated {
                    copyCoordinates(sim)
                }
            } label: {
                statusChipLabel(
                    dotColor: WGPSTheme.mint,
                    text: "Spoofing · \(detail)",
                    trailingIcon: "doc.on.doc",
                    trailingTint: WGPSTheme.mint
                )
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tap to copy spoofed coordinates")

        case .reconnecting(let attempt):
            statusChipLabel(
                dotColor: WGPSTheme.amber,
                text: "Reconnecting (attempt \(attempt))…",
                trailingIcon: nil,
                trailingTint: nil
            )

        case .dropped(let reason):
            Button {
                droppedReasonAlert = reason.isEmpty ? "Tunnel connection dropped." : reason
            } label: {
                statusChipLabel(
                    dotColor: WGPSTheme.rose,
                    text: "Connection lost",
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
                icon: "location.fill",
                active: isFollowing3D,
                label: "Center on active location"
            ) {
                searchFocused = false
                centerOnActiveLocation()
            }

            controlDivider

            verticalControlButton(
                icon: mapStyleIcon,
                active: mapStyleIndex != 0,
                label: "Cycle map style"
            ) {
                mapStyleIndex = (mapStyleIndex + 1) % 3
                showToast(mapStyleLabel)
            }

            if !session.isRouteActive {
                controlDivider

                verticalControlButton(
                    icon: "scope",
                    active: isAimMode,
                    label: isAimMode ? "Exit center-pin aim mode" : "Enable center-pin aim mode"
                ) {
                    toggleAimMode()
                }
            }

            controlDivider

            verticalControlButton(
                icon: "point.topleft.down.to.point.bottomright.curvepath",
                active: session.isRouteActive,
                label: "Open route planner"
            ) {
                searchFocused = false
                let dest = explicitDestinationCoordinate
                openRoutePlanner(
                    destinationName: dest != nil ? activeTargetName : nil,
                    destinationCoord: dest
                )
            }

            if !session.isRouteActive {
                controlDivider

                verticalControlButton(
                    icon: "dot.circle.and.hand.point.up.left.fill",
                    active: session.isJoystickActive,
                    label: session.isJoystickActive ? "Hide live joystick" : "Show live joystick"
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
                        .accessibilityLabel("Copy coordinates")
                    } else {
                        Text("Drop a pin, search, or enable Aim Mode")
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
                    .accessibilityLabel(isStarred ? "Remove from Favorites" : "Save to Favorites")
                }
            }

            // Primary Action Row
            HStack(spacing: 8) {
                trayUtilityIcon("bookmark.fill", label: "Places & Saved Routes") {
                    showPlacesSheet = true
                }

                trayUtilityIcon("gearshape.fill", label: "Settings") {
                    showSettingsSheet = true
                }

                if shouldShowMoveHere, let coord = targetCoord {
                    // Seamless Move WITHOUT stopping or leaking real GPS!
                    Button {
                        performTeleport(to: coord, name: activeTargetName)
                    } label: {
                        Label("Move here", systemImage: "location.fill")
                            .font(.subheadline.weight(.bold))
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
                        Text("Stop")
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
                        openRoutePlanner(
                            destinationName: dest != nil ? activeTargetName : nil,
                            destinationCoord: dest
                        )
                    } label: {
                        Label("Route here", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.semibold))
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
                        Text("Stop")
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
                            showToast("Pan map to aim, then tap Teleport")
                        }
                    } label: {
                        Label("Teleport here", systemImage: "location.north.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(WGPSTheme.mintInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(WGPSTheme.mint))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.connectionState == .connecting)

                    Button {
                        openRoutePlanner(
                            destinationName: targetCoord != nil ? activeTargetName : nil,
                            destinationCoord: targetCoord
                        )
                    } label: {
                        Label("Route here", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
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
                    openRoutePlanner(destinationName: activeTargetName, destinationCoord: coord)
                } label: {
                    Label("Route here from current spoof", systemImage: "arrow.triangle.turn.up.right.diamond")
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
            session.lastErrorMessage = "Pair this iPhone or import an RPPairing file in Settings before teleporting."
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
                session.lastErrorMessage = "Pair this iPhone or import an RPPairing file in Settings before using the joystick."
                return
            }
            session.startJoystick(pairingPath: pairing.pairingPath)
        }
    }

    private func openRoutePlanner(destinationName: String?, destinationCoord: CLLocationCoordinate2D?) {
        let startTuple: (name: String, coordinate: CLLocationCoordinate2D)? = session.effectiveAnchorCoordinate.map { anchor in
            let label = session.isSpoofing ? (spoofedPlaceName ?? "Current spoof") : "Current location"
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

    private func handleIncomingGPX(_ url: URL) {
        do {
            let track = try RouteBuilder.parseGPX(from: url)
            let clCoords = track.coordinates.map(\.clCoordinate)
            guard clCoords.count >= 2 else {
                session.lastErrorMessage = "GPX file needs at least 2 points."
                return
            }
            let route = RouteBuilder.buildCustomRoute(coordinates: clCoords)
            let title = track.name ?? url.deletingPathExtension().lastPathComponent
            if let first = clCoords.first {
                panCamera(to: first, spanMeters: 1600)
            }
            previewRoute = route
            routeSheetContext = RouteSheetContext(importedRoute: (title, route))
        } catch {
            session.lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Camera Helpers

    private func centerOnActiveLocation() {
        if session.isRouteActive, let sim = session.simulated {
            if isFollowing3D {
                snapCameraTo3D()
            } else {
                panCamera(to: sim, spanMeters: 750)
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
        guard let sim = session.simulated else { return }
        update3DCamera(coordinate: sim, heading: session.simulatedHeading)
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

    private func focusCameraOnRouteStart(_ route: SimulatedRoute) {
        guard let first = route.coordinates.first?.clCoordinate else { return }
        panCamera(to: first, spanMeters: 900)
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
        showToast("Copied")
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
            showToast("No coordinates in clipboard")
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

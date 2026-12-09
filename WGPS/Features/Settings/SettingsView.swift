import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WGPSCore

enum WGPSAppearanceMode: String, CaseIterable, Identifiable {
    case dark
    case light
    case auto

    static let defaultsKey = "wgps.appearance"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .auto: return "Auto"
        }
    }

    var resolvedColorScheme: ColorScheme {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .auto:
            let style = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.screen.traitCollection.userInterfaceStyle ?? .dark
            return style == .light ? .light : .dark
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(WGPSAppearanceMode.defaultsKey) private var appearanceRaw = WGPSAppearanceMode.dark.rawValue

    @State private var showImporter = false
    @State private var showPairOnDevice = false
    @State private var confirmRemovePairing = false
    @State private var tunnelIP = TunnelConfig.targetIP
    @State private var localDevVPNInstalled = LocalDevVPN.isInstalled
    @State private var savedIPConfirmation = false

    private var supportsOnDevicePairing: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    private var appVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private var appearanceMode: Binding<WGPSAppearanceMode> {
        Binding(
            get: { WGPSAppearanceMode(rawValue: appearanceRaw) ?? .dark },
            set: { appearanceRaw = $0.rawValue }
        )
    }

    var body: some View {
        NavigationStack {
            List {
                // MARK: - Pairing
                Section {
                    Label {
                        Text(pairing.hasPairingFile ? "RPPairing file installed" : "No pairing file")
                            .fontWeight(.medium)
                    } icon: {
                        Image(systemName: pairing.hasPairingFile ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(pairing.hasPairingFile ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                    }

                    if supportsOnDevicePairing {
                        Button {
                            showPairOnDevice = true
                        } label: {
                            Label("Pair on this iPhone", systemImage: "iphone.gen3.radiowaves.left.and.right")
                                .foregroundStyle(WGPSTheme.mint)
                        }
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label("Import RPPairing file…", systemImage: "doc.badge.plus")
                    }

                    Button {
                        do {
                            try pairing.importPairingFromClipboard()
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } catch {
                            session.lastErrorMessage = error.localizedDescription
                        }
                    } label: {
                        Label("Paste RPPairing from clipboard", systemImage: "doc.on.clipboard")
                    }

                    if let exportURL = pairing.exportablePairingURL {
                        ShareLink(item: exportURL) {
                            Label("Export RPPairing backup", systemImage: "square.and.arrow.up")
                        }
                    }

                    if pairing.hasPairingFile {
                        Button(role: .destructive) {
                            confirmRemovePairing = true
                        } label: {
                            Label("Remove pairing file", systemImage: "trash")
                        }
                    }
                } header: {
                    Text("Developer Pairing")
                } footer: {
                    Text(supportsOnDevicePairing
                         ? "On iOS 27, Pair on this iPhone generates an RPPairing file with zero computer via Settings › Privacy & Security › Developer Mode › Pair with Host → WGPS. You can also import, paste, or back up your RPPairing file anytime."
                         : "Import an RPPairing file created by idevice_pair (not a USB lockdown .mobiledevicepairing). In LiveContainer, copy the plist text and use Paste.")
                }

                // MARK: - Tunnel & LocalDevVPN
                Section {
                    HStack {
                        Text("Tunnel IP")
                        Spacer()
                        TextField("10.7.0.1", text: $tunnelIP)
                            .multilineTextAlignment(.trailing)
                            .font(.body.monospacedDigit())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.numbersAndPunctuation)
                            .onSubmit { saveTunnelIP() }
                    }

                    LabeledContent("LocalDevVPN") {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(session.isVPNConnected ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                                .frame(width: 8, height: 8)
                            Text(session.isVPNConnected ? "Connected" : "Not connected")
                                .foregroundStyle(session.isVPNConnected ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                        }
                    }

                    HStack {
                        Button(savedIPConfirmation ? "Saved" : "Save tunnel IP") {
                            saveTunnelIP()
                        }
                        Spacer()
                        if tunnelIP != TunnelConfig.defaultIP {
                            Button("Reset (\(TunnelConfig.defaultIP))") {
                                tunnelIP = TunnelConfig.defaultIP
                                saveTunnelIP()
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        if localDevVPNInstalled {
                            LocalDevVPN.openInstalled()
                        } else {
                            LocalDevVPN.openAppStore()
                        }
                    } label: {
                        Label(
                            localDevVPNInstalled ? "Open LocalDevVPN" : "Get LocalDevVPN (App Store)",
                            systemImage: localDevVPNInstalled ? "lock.shield.fill" : "arrow.down.app.fill"
                        )
                        .foregroundStyle(WGPSTheme.mint)
                    }
                } header: {
                    Text("Loopback Tunnel")
                } footer: {
                    Text("Connect LocalDevVPN before teleporting. Default IP is 10.7.0.1. Begin your first spoof on Wi‑Fi; it can stay active on cellular afterward.")
                }

                // MARK: - Simulation & Realism Defaults
                Section {
                    Picker("Units", selection: Binding(
                        get: { session.realism.useImperialUnits },
                        set: { imperial in
                            updateRealism { $0.useImperialUnits = imperial }
                        }
                    )) {
                        Text("Metric (km/h, km)").tag(false)
                        Text("Imperial (mph, mi)").tag(true)
                    }

                    Toggle("Traffic Stops & Red Lights", isOn: Binding(
                        get: { session.realism.trafficStopsEnabled },
                        set: { enabled in
                            updateRealism { $0.trafficStopsEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    if session.realism.trafficStopsEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Red-Light Probability")
                                Spacer()
                                Text("\(Int((session.realism.trafficStopProbability * 100).rounded()))%")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(WGPSTheme.mint)
                            }
                            Slider(
                                value: Binding(
                                    get: { session.realism.trafficStopProbability },
                                    set: { val in updateRealism { $0.trafficStopProbability = val } }
                                ),
                                in: 0.0...1.0,
                                step: 0.05
                            )
                            .tint(WGPSTheme.mint)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Natural Pace Variation")
                            Spacer()
                            Text("\(Int((session.realism.paceVariation * 100).rounded()))%")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(WGPSTheme.mint)
                        }
                        Slider(
                            value: Binding(
                                get: { session.realism.paceVariation },
                                set: { val in updateRealism { $0.paceVariation = val } }
                            ),
                            in: 0.0...1.0,
                            step: 0.05
                        )
                        .tint(WGPSTheme.mint)
                    }

                    Toggle("Moving GPS Micro-Drift", isOn: Binding(
                        get: { session.realism.movingDriftEnabled },
                        set: { enabled in
                            updateRealism { $0.movingDriftEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    Toggle("Stationary GPS Micro-Drift", isOn: Binding(
                        get: { session.realism.stationaryDriftEnabled },
                        set: { enabled in
                            updateRealism { $0.stationaryDriftEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    Toggle("Keep Running in Background", isOn: $session.keepAliveAudioEnabled)
                        .tint(WGPSTheme.mint)
                } header: {
                    Text("Realism & Background")
                } footer: {
                    Text("Keep Running plays silent audio mixed with other apps so routes and stationary holds continue smoothly when switching apps or locking your screen.")
                }

                // MARK: - Appearance
                Section {
                    Picker("Map & Chrome Theme", selection: appearanceMode) {
                        ForEach(WGPSAppearanceMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Appearance")
                }

                // MARK: - Privacy & About
                Section("Privacy") {
                    Text("100% on-device. Your pairing file stays in local app storage with restricted permissions; saved places and routes stay in UserDefaults. Zero analytics, zero accounts, nothing uploaded.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("About WGPS") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Simulation Engine", value: "WGPSCore + idevice DVT")
                    Text("WGPS is open-source software (MIT). Built for realistic on-device GPS simulation over LocalDevVPN.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        TunnelConfig.setTargetIP(tunnelIP)
                        dismiss()
                    }
                    .foregroundStyle(WGPSTheme.mint)
                }
            }
            .confirmationDialog(
                "Remove RPPairing file?",
                isPresented: $confirmRemovePairing,
                titleVisibility: .visible
            ) {
                Button("Remove Pairing", role: .destructive) {
                    try? pairing.removePairing()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You will need to pair on this iPhone or import an RPPairing file again before spoofing.")
            }
            .sheet(isPresented: $showImporter) {
                PairingDocumentPicker(
                    onPick: { url in
                        showImporter = false
                        do {
                            try pairing.importPairing(from: url)
                        } catch {
                            session.lastErrorMessage = error.localizedDescription
                        }
                    },
                    onCancel: { showImporter = false }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showPairOnDevice) {
                PairOnDeviceView(mode: .sheet)
                    .environmentObject(pairing)
            }
            .onAppear {
                localDevVPNInstalled = LocalDevVPN.isInstalled
                session.refreshVPNStatus()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    localDevVPNInstalled = LocalDevVPN.isInstalled
                    session.refreshVPNStatus()
                }
            }
        }
    }

    private func saveTunnelIP() {
        TunnelConfig.setTargetIP(tunnelIP)
        session.refreshVPNStatus()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        savedIPConfirmation = true
        Task {
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            savedIPConfirmation = false
        }
    }

    private func updateRealism(_ mutate: (inout RealismConfig) -> Void) {
        var next = session.realism
        mutate(&next)
        session.updateRealism(next)
    }
}

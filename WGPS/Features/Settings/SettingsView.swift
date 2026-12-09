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
        case .dark: return L10n.tr("settings.appearance.dark")
        case .light: return L10n.tr("settings.appearance.light")
        case .auto: return L10n.tr("settings.appearance.auto")
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark:
            return .dark
        case .light:
            return .light
        case .auto:
            return nil
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var session: SpoofSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(WGPSAppearanceMode.defaultsKey) private var appearanceRaw = WGPSAppearanceMode.dark.rawValue
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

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

    private var selectedLanguage: Binding<WGPSLanguage> {
        Binding(
            get: { WGPSLanguage(rawValue: appLanguageRaw) ?? .system },
            set: { newValue in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                appLanguageRaw = newValue.rawValue
                LocalizationManager.shared.language = newValue
            }
        )
    }

    private var activeLanguage: WGPSLanguage {
        WGPSLanguage(rawValue: appLanguageRaw) ?? .system
    }

    var body: some View {
        let _ = appLanguageRaw

        NavigationStack {
            List {
                // MARK: - Pairing
                Section {
                    Label {
                        Text(pairing.hasPairingFile ? L10n.tr("settings.pairing.installed") : L10n.tr("settings.pairing.missing"))
                            .fontWeight(.medium)
                    } icon: {
                        Image(systemName: pairing.hasPairingFile ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(pairing.hasPairingFile ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                    }

                    if supportsOnDevicePairing {
                        Button {
                            showPairOnDevice = true
                        } label: {
                            Label(L10n.tr("settings.pairing.on_device"), systemImage: "iphone.gen3.radiowaves.left.and.right")
                                .foregroundStyle(WGPSTheme.mint)
                        }
                    }

                    Button {
                        showImporter = true
                    } label: {
                        Label(L10n.tr("settings.pairing.import"), systemImage: "doc.badge.plus")
                    }

                    Button {
                        do {
                            try pairing.importPairingFromClipboard()
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } catch {
                            session.lastErrorMessage = L10n.localizedErrorMessage(for: error)
                        }
                    } label: {
                        Label(L10n.tr("settings.pairing.paste"), systemImage: "doc.on.clipboard")
                    }

                    if let exportURL = pairing.exportablePairingURL {
                        ShareLink(item: exportURL) {
                            Label(L10n.tr("settings.pairing.export"), systemImage: "square.and.arrow.up")
                        }
                    }

                    if pairing.hasPairingFile {
                        Button(role: .destructive) {
                            confirmRemovePairing = true
                        } label: {
                            Label(L10n.tr("settings.pairing.remove"), systemImage: "trash")
                        }
                    }
                } header: {
                    Text(L10n.tr("settings.pairing.section"))
                } footer: {
                    Text(supportsOnDevicePairing
                         ? L10n.tr("settings.pairing.footer_ios27")
                         : L10n.tr("settings.pairing.footer_legacy"))
                }

                // MARK: - Tunnel & LocalDevVPN
                Section {
                    HStack {
                        Text(L10n.tr("settings.tunnel.ip"))
                        Spacer()
                        TextField("10.7.0.1", text: $tunnelIP)
                            .multilineTextAlignment(.trailing)
                            .font(.body.monospacedDigit())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.numbersAndPunctuation)
                            .onSubmit { saveTunnelIP() }
                    }

                    LabeledContent(L10n.tr("settings.tunnel.vpn_label")) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(session.isVPNConnected ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                                .frame(width: 8, height: 8)
                            Text(session.isVPNConnected ? L10n.tr("settings.tunnel.connected") : L10n.tr("settings.tunnel.not_connected"))
                                .foregroundStyle(session.isVPNConnected ? WGPSTheme.statusGood : WGPSTheme.statusWarn)
                        }
                    }

                    HStack {
                        Button(savedIPConfirmation ? L10n.tr("common.saved") : L10n.tr("settings.tunnel.save_ip")) {
                            saveTunnelIP()
                        }
                        Spacer()
                        if tunnelIP != TunnelConfig.defaultIP {
                            Button(L10n.tr("settings.tunnel.reset_ip", TunnelConfig.defaultIP)) {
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
                            localDevVPNInstalled ? L10n.tr("settings.tunnel.open_vpn") : L10n.tr("settings.tunnel.get_vpn_store"),
                            systemImage: localDevVPNInstalled ? "lock.shield.fill" : "arrow.down.app.fill"
                        )
                        .foregroundStyle(WGPSTheme.mint)
                    }
                } header: {
                    Text(L10n.tr("settings.tunnel.section"))
                } footer: {
                    Text(L10n.tr("settings.tunnel.footer"))
                }

                // MARK: - Simulation & Realism Defaults
                Section {
                    Picker(L10n.tr("settings.realism.units"), selection: Binding(
                        get: { session.realism.useImperialUnits },
                        set: { imperial in
                            updateRealism { $0.useImperialUnits = imperial }
                        }
                    )) {
                        Text(L10n.tr("settings.realism.units_metric")).tag(false)
                        Text(L10n.tr("settings.realism.units_imperial")).tag(true)
                    }

                    Toggle(L10n.tr("settings.realism.traffic_stops"), isOn: Binding(
                        get: { session.realism.trafficStopsEnabled },
                        set: { enabled in
                            updateRealism { $0.trafficStopsEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    if session.realism.trafficStopsEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(L10n.tr("settings.realism.red_light_prob"))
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
                            Text(L10n.tr("settings.realism.pace_variation"))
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

                    Toggle(L10n.tr("settings.realism.moving_drift"), isOn: Binding(
                        get: { session.realism.movingDriftEnabled },
                        set: { enabled in
                            updateRealism { $0.movingDriftEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    Toggle(L10n.tr("settings.realism.stationary_drift"), isOn: Binding(
                        get: { session.realism.stationaryDriftEnabled },
                        set: { enabled in
                            updateRealism { $0.stationaryDriftEnabled = enabled }
                        }
                    ))
                    .tint(WGPSTheme.mint)

                    Toggle(L10n.tr("settings.realism.keep_alive"), isOn: $session.keepAliveAudioEnabled)
                        .tint(WGPSTheme.mint)
                } header: {
                    Text(L10n.tr("settings.realism.section"))
                } footer: {
                    Text(L10n.tr("settings.realism.footer"))
                }

                // MARK: - Language
                Section {
                    Picker(selection: selectedLanguage) {
                        ForEach(WGPSLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang)
                        }
                    } label: {
                        Label(L10n.tr("language.picker"), systemImage: "globe")
                    }
                } header: {
                    Text(L10n.tr("language.section"))
                } footer: {
                    Text(L10n.tr("language.footer"))
                }

                // MARK: - Appearance
                Section {
                    Picker(L10n.tr("settings.appearance.picker"), selection: appearanceMode) {
                        ForEach(WGPSAppearanceMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text(L10n.tr("settings.appearance.section"))
                }

                // MARK: - Privacy & About
                Section(L10n.tr("settings.privacy.section")) {
                    Text(L10n.tr("settings.privacy.body"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section(L10n.tr("settings.about.section")) {
                    LabeledContent(L10n.tr("settings.about.version"), value: appVersion)
                    LabeledContent(L10n.tr("settings.about.engine"), value: "WGPSCore + idevice DVT")
                    Text(L10n.tr("settings.about.body"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L10n.tr("settings.title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("common.done")) {
                        TunnelConfig.setTargetIP(tunnelIP)
                        dismiss()
                    }
                    .foregroundStyle(WGPSTheme.mint)
                }
            }
            .confirmationDialog(
                L10n.tr("settings.pairing.remove_dialog_title"),
                isPresented: $confirmRemovePairing,
                titleVisibility: .visible
            ) {
                Button(L10n.tr("settings.pairing.remove_dialog_confirm"), role: .destructive) {
                    try? pairing.removePairing()
                }
                Button(L10n.tr("common.cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("settings.pairing.remove_dialog_message"))
            }
            .sheet(isPresented: $showImporter) {
                PairingDocumentPicker(
                    onPick: { url in
                        showImporter = false
                        do {
                            try pairing.importPairing(from: url)
                        } catch {
                            session.lastErrorMessage = L10n.localizedErrorMessage(for: error)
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
        .environment(\.locale, activeLanguage.locale)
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

import NetworkExtension
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// First-run walkthrough: Welcome → iOS 27 On-Device Pairing (or RPPairing import) → LocalDevVPN → Map.
/// Skipped when `SetupGate.isComplete` (see `WGPSApp`).
struct SetupFlowView: View {
    @EnvironmentObject private var pairing: PairingStore
    @EnvironmentObject private var session: SpoofSession

    var onFinished: () -> Void

    @State private var step: Step
    @State private var appear = false
    @State private var showImporter = false
    @State private var showManualFallback = false
    @State private var localDevVPNInstalled = LocalDevVPN.isInstalled
    @State private var tunnelConnected = LocalDevVPN.isConnected
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    enum Step: Int, CaseIterable {
        case welcome
        case pairing
        case vpn
    }

    init(initialStep: Step = .welcome, onFinished: @escaping () -> Void) {
        _step = State(initialValue: initialStep)
        self.onFinished = onFinished
    }

    private var supportsOnDevicePairing: Bool {
        if #available(iOS 27.0, *) { return true }
        return false
    }

    var body: some View {
        let _ = appLanguageRaw
        ZStack {
            background

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    progressBar

                    Menu {
                        ForEach(WGPSLanguage.allCases) { lang in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                appLanguageRaw = lang.rawValue
                                LocalizationManager.shared.language = lang
                            } label: {
                                if (WGPSLanguage(rawValue: appLanguageRaw) ?? .system) == lang {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "globe")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.preferredLanguageCode.uppercased())
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(WGPSTheme.mint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .wgpsGlass(.regular, in: Capsule())
                    }
                    .accessibilityLabel(L10n.tr("language.picker"))
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)

                Group {
                    switch step {
                    case .welcome:
                        welcomePage
                    case .pairing:
                        pairingPage
                    case .vpn:
                        vpnPage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity)
                ))
            }
            .padding(.bottom, 8)
        }
        .preferredColorScheme(.dark)
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: step)
        .onAppear {
            withAnimation(.easeOut(duration: 0.65)) { appear = true }
            refreshVPNState()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refreshVPNState()
            }
        }
        .onChange(of: step) { _, newStep in
            if newStep == .vpn {
                refreshVPNState()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)) { _ in
            refreshVPNState()
        }
        .onChange(of: pairing.hasPairingFile) { _, hasFile in
            if hasFile, step == .welcome || step == .pairing {
                SetupGate.markInProgress()
                withAnimation { step = .vpn }
            }
        }
        .sheet(isPresented: $showImporter) {
            PairingDocumentPicker(
                onPick: { url in
                    showImporter = false
                    do {
                        try pairing.importPairing(from: url)
                        withAnimation { step = .vpn }
                    } catch {
                        session.lastErrorMessage = L10n.localizedErrorMessage(for: error)
                    }
                },
                onCancel: { showImporter = false }
            )
            .ignoresSafeArea()
        }
        .alert(L10n.tr("common.app_name"), isPresented: Binding(
            get: { session.lastErrorMessage != nil },
            set: { if !$0 { session.dismissError() } }
        )) {
            Button(L10n.tr("common.ok"), role: .cancel) { session.dismissError() }
        } message: {
            Text(session.lastErrorMessage ?? "")
        }
    }

    private func refreshVPNState() {
        localDevVPNInstalled = LocalDevVPN.isInstalled
        tunnelConnected = LocalDevVPN.isConnected
        session.refreshVPNStatus()
    }

    // MARK: - Atmosphere Chrome

    private var background: some View {
        ZStack {
            WGPSTheme.background.ignoresSafeArea()

            RadialGradient(
                colors: [
                    WGPSTheme.mint.opacity(0.20),
                    Color.clear
                ],
                center: .topTrailing,
                startRadius: 30,
                endRadius: 420
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color(red: 0.05, green: 0.16, blue: 0.14).opacity(0.85),
                    Color.clear
                ],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 380
            )
            .ignoresSafeArea()

            GeometryReader { geo in
                Path { path in
                    let spacing: CGFloat = 44
                    for x in stride(from: 0, through: geo.size.width, by: spacing) {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: geo.size.height))
                    }
                    for y in stride(from: 0, through: geo.size.height, by: spacing) {
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.035), lineWidth: 1)
            }
            .ignoresSafeArea()
        }
    }

    private var progressBar: some View {
        HStack(spacing: 8) {
            ForEach(Step.allCases, id: \.rawValue) { s in
                Capsule()
                    .fill(s.rawValue <= step.rawValue ? WGPSTheme.mint : Color.white.opacity(0.12))
                    .frame(height: 3)
                    .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("setup.progress_a11y", step.rawValue + 1, Step.allCases.count))
    }

    // MARK: - Welcome

    private var welcomePage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            VStack(spacing: 22) {
                ZStack {
                    Circle()
                        .fill(WGPSTheme.mint.opacity(0.14))
                        .frame(width: 108, height: 108)
                    Image(systemName: "location.north.circle.fill")
                        .font(.system(size: 64, weight: .light))
                        .foregroundStyle(WGPSTheme.mint)
                        .symbolEffect(.pulse, options: .repeating.speed(0.45), isActive: appear)
                }
                .opacity(appear ? 1 : 0)
                .scaleEffect(appear ? 1 : 0.85)

                VStack(spacing: 10) {
                    Text(L10n.tr("common.app_name"))
                        .font(.system(size: 48, weight: .bold, design: .rounded))
                        .tracking(-0.5)

                    Text(supportsOnDevicePairing
                         ? L10n.tr("setup.welcome.subtitle_ios27")
                         : L10n.tr("setup.welcome.subtitle_legacy"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .opacity(appear ? 1 : 0)
                .offset(y: appear ? 0 : 12)

                VStack(alignment: .leading, spacing: 10) {
                    featurePill("scope", L10n.tr("setup.welcome.feature_teleport"))
                    featurePill("car.fill", L10n.tr("setup.welcome.feature_routes"))
                    featurePill("lock.shield.fill", L10n.tr("setup.welcome.feature_private"))
                }
                .padding(16)
                .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .opacity(appear ? 1 : 0)
            }
            .padding(.horizontal, 24)

            Spacer()

            VStack(spacing: 14) {
                Text(L10n.tr("setup.welcome.duration"))
                    .font(.subheadline)
                    .foregroundStyle(.tertiary)

                primaryButton(L10n.tr("setup.welcome.get_started")) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    SetupGate.markInProgress()
                    withAnimation { step = .pairing }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
            .opacity(appear ? 1 : 0)
        }
    }

    private func featurePill(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WGPSTheme.mint)
                .frame(width: 24)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Pairing

    private var pairingPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("setup.pairing.title"))
                    .font(.title.weight(.bold))
                Text(supportsOnDevicePairing
                     ? L10n.tr("setup.pairing.body_ios27")
                     : L10n.tr("setup.pairing.body_legacy"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.top, 24)
            .padding(.bottom, 12)

            if supportsOnDevicePairing {
                PairOnDeviceView(mode: .embedded) {
                    withAnimation { step = .vpn }
                }
                .environmentObject(pairing)

                // Subtle secondary fallback for users who already have an RPPairing file.
                VStack(spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showManualFallback.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(L10n.tr("setup.pairing.manual_toggle"))
                                .font(.footnote.weight(.medium))
                            Image(systemName: showManualFallback ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)

                    if showManualFallback {
                        HStack(spacing: 10) {
                            Button {
                                showImporter = true
                            } label: {
                                Label(L10n.tr("setup.pairing.import_file"), systemImage: "doc.badge.plus")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .wgpsGlass(.interactive, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                pastePairingFromClipboard()
                            } label: {
                                Label(L10n.tr("setup.pairing.paste_plist"), systemImage: "doc.on.clipboard")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .wgpsGlass(.interactive, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            } else {
                importPairingCard
                    .padding(.horizontal, 24)
                Spacer()
                VStack(spacing: 12) {
                    primaryButton(L10n.tr("setup.pairing.import_button")) {
                        showImporter = true
                    }
                    Button {
                        pastePairingFromClipboard()
                    } label: {
                        Text(L10n.tr("settings.pairing.paste"))
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .wgpsGlass(.interactive, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
            }
        }
    }

    private func pastePairingFromClipboard() {
        do {
            try pairing.importPairingFromClipboard()
            withAnimation { step = .vpn }
        } catch {
            session.lastErrorMessage = L10n.localizedErrorMessage(for: error)
        }
    }

    private var importPairingCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepRow(1, L10n.tr("setup.pairing.manual_step_1"))
            stepRow(2, L10n.tr("setup.pairing.manual_step_2"))
            stepRow(3, L10n.tr("setup.pairing.manual_step_3"))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(WGPSTheme.mintInk)
                .frame(width: 22, height: 22)
                .background(WGPSTheme.mint, in: Circle())
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - LocalDevVPN

    private var vpnPage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)

            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill((tunnelConnected ? WGPSTheme.mint : WGPSTheme.amber).opacity(0.15))
                        .frame(width: 92, height: 92)
                    Image(systemName: tunnelConnected ? "checkmark.shield.fill" : "lock.shield.fill")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(tunnelConnected ? WGPSTheme.mint : WGPSTheme.amber)
                }

                VStack(spacing: 10) {
                    Text(tunnelConnected
                         ? L10n.tr("setup.vpn.title_connected")
                         : (localDevVPNInstalled ? L10n.tr("setup.vpn.title_connect") : L10n.tr("setup.vpn.title_install")))
                        .font(.title.weight(.bold))

                    Text(tunnelConnected
                         ? L10n.tr("setup.vpn.body_connected", TunnelConfig.targetIP)
                         : (localDevVPNInstalled
                            ? L10n.tr("setup.vpn.body_connect")
                            : L10n.tr("setup.vpn.body_install")))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 12) {
                    if localDevVPNInstalled {
                        tipRow(
                            systemImage: tunnelConnected ? "checkmark.circle.fill" : "power.circle.fill",
                            tint: tunnelConnected ? WGPSTheme.mint : WGPSTheme.amber,
                            title: tunnelConnected ? L10n.tr("setup.vpn.card_connected_title") : L10n.tr("setup.vpn.card_installed_title"),
                            detail: tunnelConnected
                                ? L10n.tr("setup.vpn.card_connected_detail", TunnelConfig.targetIP)
                                : L10n.tr("setup.vpn.card_installed_detail")
                        )
                    } else {
                        tipRow(
                            systemImage: "arrow.down.app.fill",
                            tint: WGPSTheme.mint,
                            title: L10n.tr("setup.vpn.card_install_title"),
                            detail: L10n.tr("setup.vpn.card_install_detail", TunnelConfig.defaultIP)
                        )
                    }
                    tipRow(
                        systemImage: "wifi",
                        tint: WGPSTheme.mint,
                        title: L10n.tr("setup.vpn.wifi_title"),
                        detail: L10n.tr("setup.vpn.wifi_detail")
                    )
                }
                .padding(18)
                .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .padding(.horizontal, 24)

            Spacer()

            VStack(spacing: 12) {
                if !tunnelConnected {
                    Button {
                        if localDevVPNInstalled {
                            LocalDevVPN.openInstalled()
                        } else {
                            LocalDevVPN.openAppStore()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: localDevVPNInstalled ? "lock.shield.fill" : "apple.logo")
                            Text(localDevVPNInstalled ? L10n.tr("settings.tunnel.open_vpn") : L10n.tr("setup.vpn.get_button"))
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .foregroundStyle(.primary)
                        .wgpsGlass(.interactive, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                primaryButton(tunnelConnected ? L10n.tr("setup.vpn.open_map") : L10n.tr("setup.vpn.continue_connected")) {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onFinished()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 28)
        }
    }

    private func tipRow(systemImage: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Shared

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(WGPSTheme.mintInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Capsule().fill(WGPSTheme.mint))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Gate

enum SetupGate {
    static let defaultsKey = "wgps.setupComplete"
    static let inProgressKey = "wgps.setupInProgress"

    static var isComplete: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    static var isInProgress: Bool {
        UserDefaults.standard.bool(forKey: inProgressKey)
    }

    static func markInProgress() {
        UserDefaults.standard.set(true, forKey: inProgressKey)
    }

    static func markComplete() {
        UserDefaults.standard.set(true, forKey: defaultsKey)
        UserDefaults.standard.set(false, forKey: inProgressKey)
    }

    /// Already paired *during* this walkthrough → LocalDevVPN page.
    /// Fresh install → welcome. Already-paired upgrades are handled in `WGPSApp`.
    static func initialStep(hasPairingFile: Bool) -> SetupFlowView.Step {
        if hasPairingFile, isInProgress { return .vpn }
        return .welcome
    }
}

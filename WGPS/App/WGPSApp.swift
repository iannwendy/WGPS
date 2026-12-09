import SwiftUI

@main
struct WGPSApp: App {
    @StateObject private var session = SpoofSession()
    @StateObject private var pairing = PairingStore()
    @StateObject private var localization = LocalizationManager.shared
    @AppStorage(SetupGate.defaultsKey) private var setupComplete = false
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    private var activeLanguage: WGPSLanguage {
        WGPSLanguage(rawValue: appLanguageRaw) ?? .system
    }

    /// Map when setup finished, or when already paired outside this walkthrough.
    private var showMap: Bool {
        setupComplete || (pairing.hasPairingFile && !SetupGate.isInProgress)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if showMap {
                    RootView()
                } else {
                    SetupFlowView(initialStep: SetupGate.initialStep(hasPairingFile: pairing.hasPairingFile)) {
                        SetupGate.markComplete()
                        setupComplete = true
                    }
                }
            }
            .environmentObject(session)
            .environmentObject(pairing)
            .environmentObject(localization)
            .environment(\.locale, activeLanguage.locale)
            .onChange(of: appLanguageRaw) { _, newValue in
                localization.syncFromDefaults(newValue)
            }
            .onOpenURL { url in
                handleIncoming(url)
            }
            .onAppear {
                if !setupComplete, pairing.hasPairingFile, !SetupGate.isInProgress {
                    SetupGate.markComplete()
                    setupComplete = true
                }
            }
        }
    }

    private func handleIncoming(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ["plist", "mobiledevicepairing", "mobiledevicepair"].contains(ext) {
            do {
                try pairing.importPairing(from: url)
            } catch {
                let message = L10n.localizedErrorMessage(for: error)
                pairing.lastError = message
                session.lastErrorMessage = message
            }
        } else if ext == "gpx" {
            NotificationCenter.default.post(name: .wgpsImportGPX, object: url)
        }
    }
}

extension Notification.Name {
    static let wgpsImportGPX = Notification.Name("wgpsImportGPX")
}

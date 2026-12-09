import SwiftUI

/// Root authenticated container hosting `MapHomeView`, appearance preference, and global error alerts.
struct RootView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore

    @AppStorage(WGPSAppearanceMode.defaultsKey) private var appearanceRaw = WGPSAppearanceMode.dark.rawValue
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    private var appearanceMode: WGPSAppearanceMode {
        WGPSAppearanceMode(rawValue: appearanceRaw) ?? .dark
    }

    private var activeLanguage: WGPSLanguage {
        WGPSLanguage(rawValue: appLanguageRaw) ?? .system
    }

    var body: some View {
        let _ = appLanguageRaw

        MapHomeView()
            .preferredColorScheme(appearanceMode.preferredColorScheme)
            .environment(\.locale, activeLanguage.locale)
            .tint(WGPSTheme.mint)
            .alert(L10n.tr("common.app_name"), isPresented: Binding(
                get: { session.lastErrorMessage != nil },
                set: { if !$0 { session.dismissError() } }
            )) {
                Button(L10n.tr("common.copy_error")) {
                    if let message = session.lastErrorMessage {
                        UIPasteboard.general.string = message
                    }
                    session.dismissError()
                }
                Button(L10n.tr("common.ok"), role: .cancel) {
                    session.dismissError()
                }
            } message: {
                Text(session.lastErrorMessage ?? "")
            }
    }
}

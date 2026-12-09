import SwiftUI

/// Root authenticated container hosting `MapHomeView`, appearance preference, and global error alerts.
struct RootView: View {
    @EnvironmentObject private var session: SpoofSession
    @EnvironmentObject private var pairing: PairingStore

    @AppStorage(WGPSAppearanceMode.defaultsKey) private var appearanceRaw = WGPSAppearanceMode.dark.rawValue

    private var resolvedScheme: ColorScheme {
        (WGPSAppearanceMode(rawValue: appearanceRaw) ?? .dark).resolvedColorScheme
    }

    var body: some View {
        MapHomeView()
            .environment(\.colorScheme, resolvedScheme)
            .preferredColorScheme(resolvedScheme)
            .tint(WGPSTheme.mint)
            .alert("WGPS", isPresented: Binding(
                get: { session.lastErrorMessage != nil },
                set: { if !$0 { session.dismissError() } }
            )) {
                Button("OK", role: .cancel) {
                    session.dismissError()
                }
            } message: {
                Text(session.lastErrorMessage ?? "")
            }
    }
}

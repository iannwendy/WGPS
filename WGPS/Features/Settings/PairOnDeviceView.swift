import SwiftUI
import UIKit

struct PairOnDeviceView: View {
    enum Mode {
        /// Settings sheet — Close toolbar, dismiss on Done.
        case sheet
        /// First-run setup — embedded inside `SetupFlowView`; calls `onFinished` after success.
        case embedded
    }

    @EnvironmentObject private var pairing: PairingStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(WGPSLanguage.defaultsKey) private var appLanguageRaw = WGPSLanguage.system.rawValue

    @StateObject private var host = PairOnDeviceService()
    @State private var copiedPIN = false

    var mode: Mode = .sheet
    var onFinished: (() -> Void)?

    var body: some View {
        let _ = appLanguageRaw
        Group {
            if mode == .sheet {
                NavigationStack {
                    scrollContent
                        .background(WGPSTheme.background.ignoresSafeArea())
                        .navigationTitle(L10n.tr("pair.nav_title"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(L10n.tr("common.close")) {
                                    host.resetToIdle()
                                    dismiss()
                                }
                            }
                        }
                }
            } else {
                scrollContent
            }
        }
        .onChange(of: host.phase) { _, phase in
            if case .succeeded = phase {
                pairing.refresh()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, host.isBusy {
                _ = host.pin
            }
        }
        .onDisappear {
            if host.isBusy {
                host.resetToIdle()
            }
        }
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if mode == .sheet {
                    header
                } else {
                    embeddedIntro
                }

                stepsCard

                statusCard

                if mode == .sheet {
                    tipCard
                }

                actions
            }
            .padding(mode == .embedded ? 16 : 20)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                    .foregroundStyle(WGPSTheme.mint)
                Text(L10n.tr("pair.header.title"))
                    .font(.title3.weight(.bold))
            }
            Text(L10n.tr("pair.header.body"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var embeddedIntro: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(WGPSTheme.mint)
                Text(L10n.tr("pair.embedded.title"))
                    .font(.headline)
            }
            Text(L10n.tr("pair.embedded.body"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepRow(1, L10n.tr("pair.step.1"))
            stepRow(2, L10n.tr("pair.step.2"))
            stepRow(3, L10n.tr("pair.step.3"))
            stepRow(4, L10n.tr("pair.step.4"))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

    private var tipCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.tr("pair.tip.title"), systemImage: "lightbulb.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WGPSTheme.amber)
            Text(L10n.tr("pair.tip.body"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WGPSTheme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(WGPSTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var statusCard: some View {
        VStack(spacing: 14) {
            switch host.phase {
            case .idle:
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.title2)
                    .foregroundStyle(WGPSTheme.mint)
                Text(L10n.tr("pair.status.idle_title"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.tr("pair.status.idle_body"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .advertising:
                ProgressView()
                    .tint(WGPSTheme.mint)
                Text(L10n.tr("pair.status.advertising_title"))
                    .font(.headline)
                Text(L10n.tr("pair.status.advertising_body"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .deviceConnected:
                ProgressView()
                    .tint(WGPSTheme.mint)
                Text(L10n.tr("pair.status.connected_title"))
                    .font(.headline)
                Text(L10n.tr("pair.status.connected_body"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .awaitingPIN(let pin):
                Text(L10n.tr("pair.status.pin_title"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text(pin)
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .tracking(10)
                    .monospacedDigit()
                    .foregroundStyle(WGPSTheme.mint)
                    .textSelection(.enabled)

                Button {
                    UIPasteboard.general.string = pin
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copiedPIN = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        copiedPIN = false
                    }
                } label: {
                    Label(copiedPIN ? L10n.tr("pair.status.pin_copied") : L10n.tr("pair.status.copy_pin"), systemImage: copiedPIN ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copiedPIN ? WGPSTheme.mint : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(WGPSTheme.controlFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Text(L10n.tr("pair.status.pin_hint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .succeeded:
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(WGPSTheme.statusGood)
                Text(L10n.tr("pair.status.success_title"))
                    .font(.title3.weight(.bold))
                Text(mode == .embedded
                     ? L10n.tr("pair.status.success_embedded")
                     : L10n.tr("pair.status.success_sheet"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(WGPSTheme.amber)
                Text(L10n.tr("pair.status.failed_title"))
                    .font(.title3.weight(.bold))
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .wgpsGlass(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var actions: some View {
        switch host.phase {
        case .idle, .failed:
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                host.acknowledgeFailure()
                host.start(pairingStore: pairing)
            } label: {
                Text(host.phase == .idle ? L10n.tr("pair.action.start") : L10n.tr("common.try_again"))
                    .font(.headline)
                    .foregroundStyle(WGPSTheme.mintInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Capsule().fill(WGPSTheme.mint))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

        case .succeeded:
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if let onFinished {
                    onFinished()
                } else {
                    dismiss()
                }
            } label: {
                Text(mode == .embedded ? L10n.tr("pair.action.continue_vpn") : L10n.tr("common.done"))
                    .font(.headline)
                    .foregroundStyle(WGPSTheme.mintInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Capsule().fill(WGPSTheme.mint))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)

        case .advertising, .deviceConnected, .awaitingPIN:
            VStack(spacing: 10) {
                Text(activeHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)

                Button {
                    host.resetToIdle()
                } label: {
                    Text(L10n.tr("pair.action.cancel"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(WGPSTheme.controlFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var activeHint: String {
        switch host.phase {
        case .awaitingPIN:
            return L10n.tr("pair.hint.pin")
        case .deviceConnected:
            return L10n.tr("pair.hint.connected")
        default:
            return L10n.tr("pair.hint.waiting")
        }
    }
}

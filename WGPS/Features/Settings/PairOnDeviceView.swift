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

    @StateObject private var host = PairOnDeviceService()
    @State private var copiedPIN = false

    var mode: Mode = .sheet
    var onFinished: (() -> Void)?

    var body: some View {
        Group {
            if mode == .sheet {
                NavigationStack {
                    scrollContent
                        .background(WGPSTheme.background.ignoresSafeArea())
                        .navigationTitle("Pair on this iPhone")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") {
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
                Text("Zero-computer iOS 27 pairing")
                    .font(.title3.weight(.bold))
            }
            Text("WGPS advertises a local pairable host on this iPhone. Confirm the 6-digit PIN in Developer Mode to generate your RPPairing file directly on-device.")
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
                Text("Zero-computer pairing")
                    .font(.headline)
            }
            Text("Keep WGPS running in the background while you switch briefly to Settings to confirm the 6-digit PIN.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepRow(1, "Tap Start pairing and allow Local Network + Location if prompted.")
            stepRow(2, "Allow notifications so the 6-digit PIN pops up as a banner over Settings.")
            stepRow(3, "Open Settings › Privacy & Security › Developer Mode › Pair with Host → WGPS.")
            stepRow(4, "Enter your iPhone unlock passcode first, then type WGPS’s 6-digit PIN on the next prompt.")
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
            Label("Troubleshooting", systemImage: "lightbulb.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WGPSTheme.amber)
            Text("Keep WGPS open while confirming in Developer Mode — do not force-quit. If “WGPS” disappears under Pair with Host, tap Close, reopen Pair on this iPhone, and restart pairing.")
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
                Text("Ready to advertise WGPS")
                    .font(.subheadline.weight(.semibold))
                Text("Tap Start pairing below, then switch to Settings › Developer Mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .advertising:
                ProgressView()
                    .tint(WGPSTheme.mint)
                Text("Advertising “WGPS” on this iPhone…")
                    .font(.headline)
                Text("Open Settings › Privacy & Security › Developer Mode › Pair with Host → WGPS.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .deviceConnected:
                ProgressView()
                    .tint(WGPSTheme.mint)
                Text("iPhone connected")
                    .font(.headline)
                Text("Generating your 6-digit pairing PIN…")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .awaitingPIN(let pin):
                Text("Enter this 6-digit PIN in Settings")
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
                    Label(copiedPIN ? "PIN copied" : "Copy PIN", systemImage: copiedPIN ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copiedPIN ? WGPSTheme.mint : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(WGPSTheme.controlFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Text("Enter on the second Settings prompt (after your device passcode).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .succeeded:
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(WGPSTheme.statusGood)
                Text("Paired with WGPS")
                    .font(.title3.weight(.bold))
                Text(mode == .embedded
                     ? "Your RPPairing file is saved securely. Next, connect LocalDevVPN."
                     : "RPPairing file saved securely on this iPhone. Connect LocalDevVPN, then teleport.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(WGPSTheme.amber)
                Text("Pairing did not finish")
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
                Text(host.phase == .idle ? "Start pairing" : "Try again")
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
                Text(mode == .embedded ? "Continue to LocalDevVPN" : "Done")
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
                    Text("Cancel pairing")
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
            return "Type the 6-digit PIN above into the second Settings prompt."
        case .deviceConnected:
            return "Connected — generating your 6-digit PIN…"
        default:
            return "Waiting for Settings to connect… keep WGPS running."
        }
    }
}

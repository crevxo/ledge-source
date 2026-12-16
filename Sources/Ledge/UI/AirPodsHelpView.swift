import SwiftUI

struct AirPodsHelpView: View {
    @EnvironmentObject private var vm: NotchViewModel
    @State private var route: AirPodsRoute?
    @State private var checking = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: "airpodspro")
                .font(.system(size: 16, weight: .semibold))
            Text(detail)
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Dismiss") {
                    AirPodsMonitor.shared.dismiss()
                    vm.close()
                }.buttonStyle(IslandCapsuleButtonStyle())
                Button("Bluetooth…") {
                    vm.closeImmediately()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                        NSWorkspace.shared.open(url)
                    }
                }.buttonStyle(IslandCapsuleButtonStyle(role: .prominent))
            }
        }
        .task {
            IslandCoordinator.shared.clearAirPodsIssue()
            while !Task.isCancelled {
                let next = await AirPodsHardware.snapshot()
                guard !Task.isCancelled else { return }
                route = next
                checking = false
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private var title: String {
        if checking { return "Checking AirPods…" }
        guard let route else { return "AirPods controls" }
        if route.micBusy { return "Audio input is active" }
        return route.resemblesCall ? "AirPods may be in call mode" : "AirPods playback"
    }

    private var detail: String {
        if checking { return "Checking your audio output." }
        guard let route else {
            return "Select your AirPods as the Mac’s sound output. If controls still fail, restart any calling apps and reconnect your AirPods."
        }
        if route.micBusy {
            return "During a call, a stem press can mute the mic. Wait until the call or recording ends before troubleshooting."
        }
        if route.resemblesCall {
            return "A calling app may have left your AirPods in call mode. Quit apps like WhatsApp, reconnect your AirPods, then reopen those apps."
        }
        return "Your AirPods appear to be in playback mode. Try pressing the stem again."
    }
}

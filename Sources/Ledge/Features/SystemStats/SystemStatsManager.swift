import Darwin
import SwiftUI

struct SystemStatsSnapshot: Equatable {
    let cpuPercent: Double
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let networkDownPerSecond: UInt64
    let networkUpPerSecond: UInt64
    let sampledAt: Date
}

@MainActor
final class SystemStatsManager: ObservableObject {
    static let shared = SystemStatsManager()

    @Published private(set) var snapshot: SystemStatsSnapshot?
    @Published private(set) var isSampling = false

    private var timer: Timer?
    private var previousCPU: (used: UInt64, total: UInt64)?
    private var previousNetwork: (down: UInt64, up: UInt64, date: Date)?

    private init() {}

    func start() {
        guard SettingsStore.shared.systemStatsEnabled, timer == nil else { return }
        isSampling = true
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer?.tolerance = 0.2
    }

    func stop() {
        guard timer != nil || isSampling else { return }
        timer?.invalidate()
        timer = nil
        isSampling = false
        previousCPU = nil
        previousNetwork = nil
    }

    private func sample() {
        let now = Date()
        let cpu = Self.cpuTicks()
        let cpuPercent: Double
        if let previousCPU, cpu.total > previousCPU.total {
            cpuPercent = min(100, max(0, Double(cpu.used - previousCPU.used) / Double(cpu.total - previousCPU.total) * 100))
        } else {
            cpuPercent = 0
        }
        previousCPU = cpu

        let memory = Self.memory()
        let network = Self.networkTotals()
        var downRate: UInt64 = 0
        var upRate: UInt64 = 0
        if let previousNetwork {
            let interval = max(0.1, now.timeIntervalSince(previousNetwork.date))
            downRate = UInt64(Double(network.down &- min(network.down, previousNetwork.down)) / interval)
            upRate = UInt64(Double(network.up &- min(network.up, previousNetwork.up)) / interval)
        }
        previousNetwork = (network.down, network.up, now)
        snapshot = SystemStatsSnapshot(
            cpuPercent: cpuPercent,
            memoryUsed: memory.used,
            memoryTotal: memory.total,
            networkDownPerSecond: downRate,
            networkUpPerSecond: upRate,
            sampledAt: now
        )
    }

    private nonisolated static func cpuTicks() -> (used: UInt64, total: UInt64) {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard status == KERN_SUCCESS else { return (0, 0) }
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        return (user + system + nice, user + system + idle + nice)
    }

    private nonisolated static func memory() -> (used: UInt64, total: UInt64) {
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard status == KERN_SUCCESS else { return (0, total) }
        // Match Activity Monitor's "Memory Used" = App Memory + Wired +
        // Compressed. Counting everything that is not free would report the
        // file cache as used and pin the gauge near 100% on any warm machine.
        let appPages = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        let used = (appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * UInt64(pageSize)
        return (min(used, total), total)
    }

    private nonisolated static func networkTotals() -> (down: UInt64, up: UInt64) {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return (0, 0) }
        defer { freeifaddrs(pointer) }
        var down: UInt64 = 0
        var up: UInt64 = 0
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let interface = current?.pointee {
            let flags = Int32(interface.ifa_flags)
            if flags & IFF_LOOPBACK == 0, let data = interface.ifa_data?.assumingMemoryBound(to: if_data.self).pointee {
                down &+= UInt64(data.ifi_ibytes)
                up &+= UInt64(data.ifi_obytes)
            }
            current = interface.ifa_next
        }
        return (down, up)
    }
}

struct SystemStatsWidgetView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var manager = SystemStatsManager.shared

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("System Stats", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Toggle("", isOn: $settings.systemStatsEnabled).labelsHidden()
            }
            if !settings.systemStatsEnabled {
                Text("Off by default. Ledge samples every two seconds only while this pane is visible.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Enable While Visible") {
                    settings.systemStatsEnabled = true
                    manager.start()
                }.buttonStyle(.borderedProminent)
            } else if let stats = manager.snapshot {
                statRow("CPU", value: String(format: "%.0f%%", stats.cpuPercent), fraction: stats.cpuPercent / 100)
                statRow("Memory", value: "\(Self.bytes(stats.memoryUsed)) / \(Self.bytes(stats.memoryTotal))", fraction: stats.memoryTotal > 0 ? Double(stats.memoryUsed) / Double(stats.memoryTotal) : 0)
                HStack(spacing: 18) {
                    Label("↓ \(Self.bytes(stats.networkDownPerSecond))/s", systemImage: "arrow.down")
                    Label("↑ \(Self.bytes(stats.networkUpPerSecond))/s", systemImage: "arrow.up")
                }.font(.system(size: 11, design: .monospaced))
            } else {
                ProgressView()
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .onAppear { manager.start() }
        .onDisappear { manager.stop() }
        .onChange(of: settings.systemStatsEnabled) { _, enabled in enabled ? manager.start() : manager.stop() }
    }

    private func statRow(_ title: String, value: String, fraction: Double) -> some View {
        VStack(spacing: 5) {
            HStack { Text(title); Spacer(); Text(value).monospacedDigit() }.font(.system(size: 11))
            ProgressView(value: min(1, max(0, fraction))).tint(.white.opacity(0.8))
        }
    }

    private static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .memory)
    }
}

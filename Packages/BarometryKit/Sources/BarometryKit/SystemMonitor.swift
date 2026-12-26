// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Observation
import os

public struct SamplingDemand: Equatable, Sendable {
    public enum Sensors: Equatable, Sendable {
        case none
        case menuBar
        case full
    }

    public var sensors: Sensors
    public var frequencies: Bool
    public var diskSpace: Bool
    public var diskActivity: Bool
    public var battery: Bool
    public var batteryHealth: Bool

    public static let all = SamplingDemand(
        sensors: .full,
        frequencies: true,
        diskSpace: true,
        diskActivity: true,
        battery: true,
        batteryHealth: true
    )

    public init(
        sensors: Sensors,
        frequencies: Bool,
        diskSpace: Bool,
        diskActivity: Bool,
        battery: Bool,
        batteryHealth: Bool
    ) {
        self.sensors = sensors
        self.frequencies = frequencies
        self.diskSpace = diskSpace
        self.diskActivity = diskActivity
        self.battery = battery
        self.batteryHealth = batteryHealth
    }

    public init(
        isDashboardVisible: Bool,
        visibleDetail: DashboardSection? = nil,
        visibleMenuBarModules: Set<MenuBarModule>,
        hiddenDashboardSections: Set<DashboardSection>,
        monitorsLowBattery: Bool
    ) {
        func shows(_ section: DashboardSection) -> Bool {
            isDashboardVisible && (visibleDetail == section || !hiddenDashboardSections.contains(section))
        }

        let showsCPU = shows(.cpu)
        let showsGPU = shows(.gpu)
        let showsPower = shows(.power)

        if showsPower || showsGPU {
            sensors = .full
        } else if showsCPU || visibleMenuBarModules.contains(.sensors) {
            sensors = .menuBar
        } else {
            sensors = .none
        }

        frequencies = showsCPU || showsGPU
        diskSpace = shows(.disk)
        diskActivity = diskSpace || !hiddenDashboardSections.contains(.disk)
        battery = showsPower || visibleMenuBarModules.contains(.battery) || monitorsLowBattery
        batteryHealth = showsPower
    }

    func needsImmediateRefresh(after previous: SamplingDemand) -> Bool {
        if frequencies && !previous.frequencies { return true }
        if diskSpace && !previous.diskSpace { return true }
        if battery && !previous.battery { return true }
        if batteryHealth && !previous.batteryHealth { return true }
        switch (previous.sensors, sensors) {
        case (.none, .menuBar), (.none, .full), (.menuBar, .full):
            return true
        default:
            return false
        }
    }
}

struct TimedCache<Value> {
    let interval: Duration
    private var entry: (value: Value, updatedAt: ContinuousClock.Instant)?

    init(interval: Duration) {
        self.interval = interval
    }

    var cached: Value? {
        entry?.value
    }

    mutating func value(at now: ContinuousClock.Instant, refresh: () -> Value) -> Value {
        if let entry, now - entry.updatedAt < interval {
            return entry.value
        }
        let fresh = refresh()
        entry = (fresh, now)
        return fresh
    }
}

/// One reading from every sampler. A nil field means the reading wasn't available this tick.
struct Snapshot: Sendable {
    var cpu: CPUSample?
    var memory: MemorySample?
    var network: NetworkSample?
    var disk: DiskSample?
    var otherVolumes: [DiskSample] = []
    var diskActivity: DiskActivity?
    var battery: BatterySample?
    var gpu: GPUSample?
    var sensors: SensorSample?
    var frequencies: FrequencySample?
    var processes: TopApps?
}

struct SampleRequest: Sendable {
    let networkInterface: String?
    let demand: SamplingDemand
    let includingProcesses: Bool
    let frequencySession: UInt64
    let diskActivitySession: UInt64
    let processSession: UInt64
}

/// Owns the samplers and runs them off the main actor.
actor SamplingEngine {
    private let logger = Logger(subsystem: "tech.wolff.barometry", category: "Sampling")
    // Lazy so setup work (CPU topology, SMC key discovery, IOReport subscription) runs on
    // the first sample, off the main actor, rather than when the monitor is created.
    private lazy var cpu = CPUSampler()
    private lazy var memory = MemorySampler()
    private lazy var network = NetworkSampler()
    private lazy var hasBattery = BatterySampler.isInstalled
    private var sensors: SensorsSampler?
    private var frequencies: FrequencySampler?
    private var diskActivity: DiskActivitySampler?
    private var processes: ProcessSampler?
    private var frequencySession: UInt64 = 0
    private var diskActivitySession: UInt64 = 0
    private var processSession: UInt64 = 0

    /// Free space and battery health change slowly, and reading free space costs more than
    /// every other sampler combined (macOS validates volumes over IPC), so they're refreshed less often.
    private static let slowRefreshInterval = Duration.seconds(60)
    private var diskCache = TimedCache<DiskReadings>(interval: slowRefreshInterval)
    private var batteryHealthCache = TimedCache<BatteryHealth?>(interval: slowRefreshInterval)

    private struct DiskReadings {
        let disk: DiskSample?
        let otherVolumes: [DiskSample]
    }

    func sample(_ request: SampleRequest) -> Snapshot {
        let now = ContinuousClock.now
        let disk = sampleDiskSpace(enabled: request.demand.diskSpace, at: now)
        return Snapshot(
            cpu: attempt("CPU") { try cpu.sample() },
            memory: attempt("memory") { try memory.sample() },
            network: network.sample(interface: request.networkInterface),
            disk: disk?.disk,
            otherVolumes: disk?.otherVolumes ?? [],
            diskActivity: sampleDiskActivity(enabled: request.demand.diskActivity, session: request.diskActivitySession),
            battery: sampleBattery(demand: request.demand, at: now),
            gpu: GPUSampler.sample(),
            sensors: sampleSensors(demand: request.demand.sensors),
            frequencies: sampleFrequencies(enabled: request.demand.frequencies, session: request.frequencySession),
            processes: sampleProcesses(enabled: request.includingProcesses, session: request.processSession)
        )
    }

    func sampleProcesses(session: UInt64) -> TopApps? {
        if session != processSession {
            processes?.reset()
            processSession = session
        }
        if processes == nil {
            processes = ProcessSampler()
        }
        return processes?.sample()
    }

    private func sampleProcesses(enabled: Bool, session: UInt64) -> TopApps? {
        if session != processSession {
            processes?.reset()
            processSession = session
        }
        guard enabled else {
            processes?.reset()
            return nil
        }
        return sampleProcesses(session: session)
    }

    private func sampleSensors(demand: SamplingDemand.Sensors) -> SensorSample? {
        guard demand != .none else {
            sensors?.markStale()
            return nil
        }
        if sensors == nil {
            sensors = SensorsSampler()
        }
        return sensors?.sample(demand: demand)
    }

    private func sampleFrequencies(enabled: Bool, session: UInt64) -> FrequencySample? {
        if session != frequencySession {
            frequencies?.reset()
            frequencySession = session
        }
        guard enabled else {
            frequencies?.reset()
            return nil
        }
        if frequencies == nil {
            frequencies = FrequencySampler()
        }
        return frequencies?.sample()
    }

    private func sampleDiskActivity(enabled: Bool, session: UInt64) -> DiskActivity? {
        if session != diskActivitySession {
            diskActivity?.reset()
            diskActivitySession = session
        }
        guard enabled else {
            diskActivity?.reset()
            return nil
        }
        if diskActivity == nil {
            diskActivity = DiskActivitySampler()
        }
        return diskActivity?.sample()
    }

    private func sampleDiskSpace(enabled: Bool, at now: ContinuousClock.Instant) -> DiskReadings? {
        guard enabled else {
            return diskCache.cached
        }
        return diskCache.value(at: now) {
            DiskReadings(
                disk: attempt("disk") { try DiskSampler.sample() },
                otherVolumes: DiskSampler.otherVolumes()
            )
        }
    }

    private func sampleBattery(demand: SamplingDemand, at now: ContinuousClock.Instant) -> BatterySample? {
        guard demand.battery, hasBattery else { return nil }
        var battery = BatterySampler.sample()
        if demand.batteryHealth {
            battery?.health = batteryHealthCache.value(at: now) {
                BatterySampler.health()
            }
        } else {
            battery?.health = batteryHealthCache.cached ?? nil
        }
        return battery
    }

    private func attempt<Sample>(_ name: String, _ read: () throws -> Sample?) -> Sample? {
        do {
            return try read()
        } catch {
            logger.error("Reading \(name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}

/// Latest system readings and recent history, refreshed on a fixed interval.
@MainActor
@Observable
public final class SystemMonitor {
    public static let historyCapacity = 120

    public private(set) var cpu: CPUSample?
    public private(set) var memory: MemorySample?
    public private(set) var network: NetworkSample?
    public private(set) var disk: DiskSample?
    /// Mounted local volumes other than the startup disk.
    public private(set) var otherVolumes: [DiskSample] = []
    public private(set) var diskActivity: DiskActivity?
    public private(set) var battery: BatterySample?
    public private(set) var gpu: GPUSample?
    public private(set) var sensors: SensorSample?
    public private(set) var frequencies: FrequencySample?
    /// Nil unless `samplesProcesses` is on, and for the first reading after it turns on.
    public private(set) var processes: TopApps?

    public private(set) var cpuHistory = History<CPULoad>(capacity: historyCapacity)
    public private(set) var networkHistory = History<NetworkSample>(capacity: historyCapacity)
    public private(set) var gpuHistory = History<Percent>(capacity: historyCapacity)
    public private(set) var memoryHistory = History<Percent>(capacity: historyCapacity)
    public private(set) var powerHistory = History<Power>(capacity: historyCapacity)
    public private(set) var diskActivityHistory = History<DiskActivity>(capacity: historyCapacity)

    /// Time between readings.
    @ObservationIgnored public var interval: Duration {
        didSet {
            guard interval != oldValue, loop != nil else { return }
            reschedule()
        }
    }

    @ObservationIgnored public var demand: SamplingDemand {
        didSet {
            guard demand != oldValue else { return }
            if !demand.frequencies {
                frequencySession &+= 1
                if frequencies != nil { frequencies = nil }
            }
            if !demand.diskActivity {
                diskActivitySession &+= 1
                if diskActivity != nil { diskActivity = nil }
            }
            if demand.sensors == .none, sensors != nil {
                sensors = nil
            }
            if !demand.battery, battery != nil {
                battery = nil
            }
            guard loop != nil, demand.needsImmediateRefresh(after: oldValue) else { return }
            restart(after: .zero)
        }
    }

    /// Whether to rank processes, which costs a few milliseconds per reading. Turning it on
    /// takes a first reading immediately, so usage is ready by the next tick.
    public var samplesProcesses = false {
        didSet {
            guard samplesProcesses != oldValue else { return }
            guard samplesProcesses, loop != nil else {
                processSession &+= 1
                if processes != nil { processes = nil }
                return
            }
            let session = processSession
            Task {
                let processes = await engine.sampleProcesses(session: session)
                if samplesProcesses, self.processSession == session, let processes, self.processes != processes {
                    self.processes = processes
                }
            }
        }
    }

    /// BSD name of the interface to measure, or nil for the primary interface.
    @ObservationIgnored public var networkInterface: String?

    @ObservationIgnored private let engine = SamplingEngine()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastSampledAt: ContinuousClock.Instant?
    @ObservationIgnored private var frequencySession: UInt64 = 0
    @ObservationIgnored private var diskActivitySession: UInt64 = 0
    @ObservationIgnored private var processSession: UInt64 = 0

    public init(interval: Duration = .seconds(2), demand: SamplingDemand = .all) {
        self.interval = interval
        self.demand = demand
    }

    public func start() {
        start(after: .zero)
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    private func start(after delay: Duration) {
        guard loop == nil else { return }
        loop = Task {
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            while !Task.isCancelled {
                let request = SampleRequest(
                    networkInterface: networkInterface,
                    demand: demand,
                    includingProcesses: samplesProcesses,
                    frequencySession: frequencySession,
                    diskActivitySession: diskActivitySession,
                    processSession: processSession
                )
                let snapshot = await engine.sample(request)
                guard !Task.isCancelled else { return }
                lastSampledAt = .now
                apply(snapshot)
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func reschedule() {
        restart(after: Self.remainingDelay(interval: interval, since: lastSampledAt, now: .now))
    }

    private func restart(after delay: Duration) {
        stop()
        start(after: delay)
    }

    static func remainingDelay(
        interval: Duration,
        since lastSampledAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant
    ) -> Duration {
        guard let lastSampledAt else { return .zero }
        return max(.zero, interval - (now - lastSampledAt))
    }

    func apply(_ snapshot: Snapshot) {
        if cpu != snapshot.cpu { cpu = snapshot.cpu }
        if memory != snapshot.memory { memory = snapshot.memory }
        if network != snapshot.network { network = snapshot.network }
        if disk != snapshot.disk { disk = snapshot.disk }
        if otherVolumes != snapshot.otherVolumes { otherVolumes = snapshot.otherVolumes }
        let nextDiskActivity = demand.diskActivity ? snapshot.diskActivity : nil
        if diskActivity != nextDiskActivity { diskActivity = nextDiskActivity }
        let nextBattery = demand.battery ? snapshot.battery : nil
        if battery != nextBattery { battery = nextBattery }
        if gpu != snapshot.gpu { gpu = snapshot.gpu }
        let nextSensors = demand.sensors != .none ? snapshot.sensors : nil
        if sensors != nextSensors { sensors = nextSensors }
        let nextFrequencies = demand.frequencies ? snapshot.frequencies : nil
        if frequencies != nextFrequencies { frequencies = nextFrequencies }
        let nextProcesses = samplesProcesses ? snapshot.processes : nil
        if processes != nextProcesses { processes = nextProcesses }

        if let cpu = snapshot.cpu {
            cpuHistory.append(cpu.total)
        }
        if let network = snapshot.network {
            networkHistory.append(network)
        }
        if let gpu = snapshot.gpu {
            gpuHistory.append(gpu.utilization)
        }
        if let memory = snapshot.memory {
            memoryHistory.append(memory.pressure.percent)
        }
        if let power = nextSensors?.systemPower {
            powerHistory.append(power)
        }
        if let activity = nextDiskActivity {
            diskActivityHistory.append(activity)
        }
    }
}

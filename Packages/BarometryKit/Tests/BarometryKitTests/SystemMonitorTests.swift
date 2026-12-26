// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Observation
import Synchronization
import Testing
@testable import BarometryKit

struct SamplingDemandTests {
    @Test func closedDashboardWithDefaultModulesSkipsDashboardOnlySamplers() {
        let demand = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: Set(MenuBarModule.allCases),
            hiddenDashboardSections: [],
            monitorsLowBattery: true
        )

        #expect(demand.sensors == .menuBar)
        #expect(!demand.frequencies)
        #expect(!demand.diskSpace)
        #expect(demand.diskActivity)
        #expect(demand.battery)
        #expect(!demand.batteryHealth)
    }

    @Test func closedDashboardWithoutSensorsModuleSkipsSensors() {
        let demand = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [],
            monitorsLowBattery: false
        )

        #expect(demand.sensors == .none)
        #expect(!demand.battery)
    }

    @Test func lowBatteryCutoffKeepsBatteryDemandActiveWhenBatteryModuleIsHidden() {
        let demand = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [],
            monitorsLowBattery: true
        )

        #expect(demand.battery)
        #expect(!demand.batteryHealth)
    }

    @Test func hidingDiskSectionDisablesDiskActivityAndDiskSpace() {
        let closed = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [.disk],
            monitorsLowBattery: false
        )
        let open = SamplingDemand(
            isDashboardVisible: true,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [.disk],
            monitorsLowBattery: false
        )

        #expect(!closed.diskActivity)
        #expect(!closed.diskSpace)
        #expect(!open.diskActivity)
        #expect(!open.diskSpace)
    }

    @Test func openDashboardEnablesFullSensorsFrequenciesDiskAndBatteryHealth() {
        let demand = SamplingDemand(
            isDashboardVisible: true,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [],
            monitorsLowBattery: false
        )

        #expect(demand == .all)
    }

    @Test func openDashboardRespectsHiddenSections() {
        let cpuOnly = SamplingDemand(
            isDashboardVisible: true,
            visibleMenuBarModules: [],
            hiddenDashboardSections: [.gpu, .power, .disk],
            monitorsLowBattery: false
        )
        let networkOnly = SamplingDemand(
            isDashboardVisible: true,
            visibleMenuBarModules: [],
            hiddenDashboardSections: [.cpu, .gpu, .power, .disk],
            monitorsLowBattery: false
        )

        #expect(cpuOnly.sensors == .menuBar)
        #expect(cpuOnly.frequencies)
        #expect(!cpuOnly.battery)
        #expect(!cpuOnly.batteryHealth)

        #expect(networkOnly.sensors == .none)
        #expect(!networkOnly.frequencies)
    }

    @Test func switchingDetailsUpdatesDemandForHiddenSections() {
        func demand(_ detail: DashboardSection?) -> SamplingDemand {
            SamplingDemand(
                isDashboardVisible: true,
                visibleDetail: detail,
                visibleMenuBarModules: [.cpu, .gpu],
                hiddenDashboardSections: [.cpu, .gpu, .power, .disk],
                monitorsLowBattery: false
            )
        }

        let cpu = demand(.cpu)
        let gpu = demand(.gpu)
        let disk = demand(.disk)
        let unpinned = demand(nil)

        #expect(cpu.frequencies)
        #expect(cpu.sensors == .menuBar)
        #expect(gpu.frequencies)
        #expect(gpu.sensors == .full)
        #expect(!gpu.battery)
        #expect(disk.diskSpace)
        #expect(disk.diskActivity)
        #expect(!disk.frequencies)
        #expect(!unpinned.frequencies)
        #expect(unpinned.sensors == .none)
        #expect(demand(.memory) == unpinned)
        #expect(cpu.needsImmediateRefresh(after: unpinned))
        #expect(gpu.needsImmediateRefresh(after: cpu))
        #expect(!unpinned.needsImmediateRefresh(after: gpu))
    }

    @Test(arguments: [MenuBarModule.sensors, .battery, .keepAwake])
    func powerDetailsRestoreFullSensorsAndBatteryHealthUntilDismissed(module: MenuBarModule) {
        func demand(isVisible: Bool) -> SamplingDemand {
            SamplingDemand(
                isDashboardVisible: isVisible,
                visibleDetail: DashboardSection(module),
                visibleMenuBarModules: [module],
                hiddenDashboardSections: [.cpu, .gpu, .power, .disk],
                monitorsLowBattery: false
            )
        }

        let open = demand(isVisible: true)
        let closed = demand(isVisible: false)

        #expect(open.sensors == .full)
        #expect(open.battery)
        #expect(open.batteryHealth)
        #expect(!open.frequencies)
        #expect(open.needsImmediateRefresh(after: closed))
        #expect(closed.sensors == (module == .sensors ? .menuBar : .none))
        #expect(closed.battery == (module == .battery))
        #expect(!closed.batteryHealth)
    }

    @Test func immediateRefreshTriggersOnlyWhenDemandExpands() {
        let closed = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: [.cpu, .sensors],
            hiddenDashboardSections: [],
            monitorsLowBattery: false
        )
        let closedNoSensors = SamplingDemand(
            isDashboardVisible: false,
            visibleMenuBarModules: [.cpu],
            hiddenDashboardSections: [],
            monitorsLowBattery: false
        )
        let open = SamplingDemand.all

        #expect(open.needsImmediateRefresh(after: closed))
        #expect(!closed.needsImmediateRefresh(after: open))
        #expect(!closed.needsImmediateRefresh(after: closed))
        #expect(closed.needsImmediateRefresh(after: closedNoSensors))
        #expect(!closedNoSensors.needsImmediateRefresh(after: closed))
    }
}

struct TimedCacheTests {
    private let start = ContinuousClock.now

    @Test func reusesCachedValueUntilIntervalElapses() {
        var cache = TimedCache<Int>(interval: .seconds(60))
        var refreshes = 0
        func read(at time: ContinuousClock.Instant) -> Int {
            cache.value(at: time) {
                refreshes += 1
                return refreshes
            }
        }

        #expect(cache.cached == nil)
        #expect(read(at: start) == 1)
        #expect(cache.cached == 1)
        #expect(read(at: start + .seconds(59)) == 1)
        #expect(read(at: start + .seconds(60)) == 2)
        #expect(refreshes == 2)
    }
}

@MainActor
struct SystemMonitorTests {
    private let start = ContinuousClock.now

    private func fullSnapshot(cpuUser: Double = 0.25) -> Snapshot {
        Snapshot(
            cpu: CPUSample(
                total: CPULoad(user: Percent(cpuUser), system: Percent(0.05)),
                cores: [CoreLoad(id: 0, kind: .performance, load: CPULoad(user: Percent(cpuUser), system: Percent(0.05)))]
            ),
            memory: MemorySample(
                total: ByteCount(bytes: 16_000_000_000),
                app: ByteCount(bytes: 4_000_000_000),
                wired: ByteCount(bytes: 2_000_000_000),
                compressed: ByteCount(bytes: 1_000_000_000),
                cached: ByteCount(bytes: 3_000_000_000),
                pressure: MemoryPressure(level: .normal, percent: Percent(0.2))
            ),
            network: NetworkSample(
                interface: "en0",
                upload: ByteRate(bytesPerSecond: 1_000),
                download: ByteRate(bytesPerSecond: 2_000),
                address: "192.168.1.2"
            ),
            disk: DiskSample(
                name: "Macintosh HD",
                total: ByteCount(bytes: 500_000_000_000),
                available: ByteCount(bytes: 200_000_000_000)
            ),
            otherVolumes: [
                DiskSample(
                    name: "Archive",
                    total: ByteCount(bytes: 1_000_000_000_000),
                    available: ByteCount(bytes: 600_000_000_000)
                ),
            ],
            diskActivity: DiskActivity(
                read: ByteRate(bytesPerSecond: 500),
                write: ByteRate(bytesPerSecond: 300)
            ),
            battery: BatterySample(charge: Percent(0.8), state: .charged),
            gpu: GPUSample(utilization: Percent(0.15), memoryInUse: ByteCount(bytes: 500_000_000)),
            sensors: SensorSample(
                cpuTemperature: Temperature(celsius: 45),
                gpuTemperature: Temperature(celsius: 42),
                systemPower: Power(watts: 12),
                fans: [Fan(id: 0, rpm: 0, maximumRPM: 6000)]
            ),
            frequencies: FrequencySample(
                cores: [.performance: Frequency(megahertz: 2400)],
                gpu: Frequency(megahertz: 600),
                gpuMaximum: Frequency(megahertz: 1400)
            ),
            processes: TopApps(byCPU: [], byMemory: [], byPower: [])
        )
    }

    @Test func remainingDelayAvoidsImmediateTickWhenIntervalLengthens() {
        #expect(SystemMonitor.remainingDelay(interval: .seconds(5), since: start, now: start + .milliseconds(300)) == .milliseconds(4700))
        #expect(SystemMonitor.remainingDelay(interval: .seconds(1), since: start, now: start + .seconds(3)) == .zero)
        #expect(SystemMonitor.remainingDelay(interval: .seconds(2), since: start, now: start + .milliseconds(500)) == .milliseconds(1500))
        #expect(SystemMonitor.remainingDelay(interval: .seconds(2), since: nil, now: start) == .zero)
    }

    @Test func applySkipsObservationNotificationsWhenReadingsAreUnchanged() {
        let monitor = SystemMonitor(demand: .all)
        monitor.samplesProcesses = true
        let snapshot = fullSnapshot()
        monitor.apply(snapshot)

        let changed = Mutex(false)
        withObservationTracking {
            _ = monitor.cpu
            _ = monitor.memory
            _ = monitor.network
            _ = monitor.disk
            _ = monitor.otherVolumes
            _ = monitor.diskActivity
            _ = monitor.battery
            _ = monitor.gpu
            _ = monitor.sensors
            _ = monitor.frequencies
            _ = monitor.processes
        } onChange: {
            changed.withLock { $0 = true }
        }

        monitor.apply(snapshot)

        #expect(!changed.withLock { $0 })
    }

    @Test func applyNotifiesOnlyPropertiesWhoseValueChanged() {
        let monitor = SystemMonitor(demand: .all)
        monitor.apply(fullSnapshot(cpuUser: 0.25))

        let cpuChanged = Mutex(false)
        withObservationTracking {
            _ = monitor.cpu
        } onChange: {
            cpuChanged.withLock { $0 = true }
        }

        let diskChanged = Mutex(false)
        withObservationTracking {
            _ = monitor.disk
            _ = monitor.otherVolumes
            _ = monitor.battery
            _ = monitor.sensors
            _ = monitor.frequencies
        } onChange: {
            diskChanged.withLock { $0 = true }
        }

        monitor.apply(fullSnapshot(cpuUser: 0.5))

        #expect(cpuChanged.withLock { $0 })
        #expect(!diskChanged.withLock { $0 })
    }

    @Test func applyIgnoresInFlightReadingsDisabledByDemand() {
        let monitor = SystemMonitor(
            demand: SamplingDemand(
                sensors: .none,
                frequencies: false,
                diskSpace: false,
                diskActivity: false,
                battery: false,
                batteryHealth: false
            )
        )
        monitor.samplesProcesses = false

        monitor.apply(fullSnapshot())

        #expect(monitor.sensors == nil)
        #expect(monitor.frequencies == nil)
        #expect(monitor.diskActivity == nil)
        #expect(monitor.battery == nil)
        #expect(monitor.processes == nil)
        #expect(monitor.powerHistory.isEmpty)
        #expect(monitor.diskActivityHistory.isEmpty)
    }

    @Test func disablingDemandClearsVolatileReadingsWhileKeepingCachedDisk() {
        let monitor = SystemMonitor(demand: .all)
        monitor.apply(fullSnapshot())

        monitor.demand = SamplingDemand(
            sensors: .none,
            frequencies: false,
            diskSpace: false,
            diskActivity: false,
            battery: false,
            batteryHealth: false
        )

        #expect(monitor.sensors == nil)
        #expect(monitor.frequencies == nil)
        #expect(monitor.diskActivity == nil)
        #expect(monitor.battery == nil)
        #expect(monitor.disk != nil)
        #expect(!monitor.otherVolumes.isEmpty)
    }
}

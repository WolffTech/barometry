// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

protocol SMCClient {
    func allKeys() -> [String]
    func dataType(_ key: String) -> String?
    func number(_ key: String) -> Double?
}

extension SMC: SMCClient {}

/// Reads temperatures, system power, and fans from the SMC.
struct SensorsSampler {
    /// Each SMC read costs about 0.2 ms and an M3 Pro has ~80 die sensors, so each tick
    /// reads only this fraction of them and averages the latest value of every sensor.
    private static let temperatureBatches = 4

    private struct TemperatureGroup {
        let keys: [String]
        private var latest: [String: Double] = [:]
        private var nextBatch = 0
        private var isStale = true

        mutating func markStale() {
            isStale = true
        }

        mutating func sample(from smc: any SMCClient, batches: Int) -> Temperature? {
            if isStale {
                for key in keys {
                    latest[key] = smc.number(key)
                }
                nextBatch = 0
                isStale = false
            } else {
                for (offset, key) in keys.enumerated() where offset % batches == nextBatch {
                    latest[key] = smc.number(key)
                }
                nextBatch = (nextBatch + 1) % batches
            }
            return SensorSample.meanTemperature(keys.compactMap { latest[$0] })
        }
    }

    private let smc: (any SMCClient)?
    private var cpuTemperatures: TemperatureGroup
    private var gpuTemperatures: TemperatureGroup
    private let fanMaximumRPMs: [Double?]

    init(smc: (any SMCClient)? = SMC()) {
        self.smc = smc
        // Apple Silicon names CPU die sensors Tp*/Te* (performance/efficiency) and GPU
        // sensors Tg*. The exact keys differ per chip, so match by prefix once at startup.
        let floatKeys = smc.map { smc in smc.allKeys().filter { $0.hasPrefix("T") && smc.dataType($0) == "flt " } } ?? []
        cpuTemperatures = TemperatureGroup(keys: floatKeys.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") })
        gpuTemperatures = TemperatureGroup(keys: floatKeys.filter { $0.hasPrefix("Tg") })
        let fanCount = max(smc?.number("FNum").map { Int($0) } ?? 0, 0)
        fanMaximumRPMs = (0..<fanCount).map { smc?.number("F\($0)Mx") }
    }

    mutating func sample(demand: SamplingDemand.Sensors = .full) -> SensorSample? {
        switch demand {
        case .none:
            markStale()
            return nil
        case .menuBar:
            guard let smc else { return nil }
            gpuTemperatures.markStale()
            return SensorSample(
                cpuTemperature: cpuTemperatures.sample(from: smc, batches: Self.temperatureBatches),
                gpuTemperature: nil,
                systemPower: smc.number("PSTR").map(Power.init(watts:)),
                fans: []
            )
        case .full:
            guard let smc else { return nil }
            return SensorSample(
                cpuTemperature: cpuTemperatures.sample(from: smc, batches: Self.temperatureBatches),
                gpuTemperature: gpuTemperatures.sample(from: smc, batches: Self.temperatureBatches),
                systemPower: smc.number("PSTR").map(Power.init(watts:)),
                fans: fanMaximumRPMs.enumerated().compactMap { index, maximumRPM in
                    smc.number("F\(index)Ac").map { rpm in
                        Fan(id: index, rpm: rpm, maximumRPM: maximumRPM)
                    }
                }
            )
        }
    }

    mutating func markStale() {
        cpuTemperatures.markStale()
        gpuTemperatures.markStale()
    }
}

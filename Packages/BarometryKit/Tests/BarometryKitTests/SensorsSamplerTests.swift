// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Testing
@testable import BarometryKit

struct SensorsSamplerTests {
    private final class FakeSMC: SMCClient {
        var keys: [String]
        var types: [String: String]
        var values: [String: Double]
        var readKeys: [String] = []

        init(keys: [String], types: [String: String], values: [String: Double]) {
            self.keys = keys
            self.types = types
            self.values = values
        }

        func allKeys() -> [String] {
            keys
        }

        func dataType(_ key: String) -> String? {
            types[key]
        }

        func number(_ key: String) -> Double? {
            readKeys.append(key)
            return values[key]
        }
    }

    private func makeSMC() -> FakeSMC {
        let temperatureKeys = ["Tp01", "Tp02", "Te01", "Te02", "Tg01", "Tg02", "Tg03", "Tg04"]
        let types = Dictionary(uniqueKeysWithValues: temperatureKeys.map { ($0, "flt ") })
        let values: [String: Double] = [
            "Tp01": 40, "Tp02": 50, "Te01": 44, "Te02": 46,
            "Tg01": 60, "Tg02": 64, "Tg03": 68, "Tg04": 72,
            "PSTR": 18.5,
            "FNum": 2,
            "F0Ac": 1500, "F0Mx": 6000,
            "F1Ac": 1600, "F1Mx": 6500,
        ]
        return FakeSMC(keys: temperatureKeys, types: types, values: values)
    }

    @Test func cachesFanMaximumRPMsInInit() throws {
        let smc = makeSMC()
        var sampler = SensorsSampler(smc: smc)
        #expect(smc.readKeys == ["FNum", "F0Mx", "F1Mx"])

        smc.readKeys.removeAll()
        let firstRaw = sampler.sample(demand: .full)
        let secondRaw = sampler.sample(demand: .full)
        let first = try #require(firstRaw)
        let second = try #require(secondRaw)

        #expect(!smc.readKeys.contains("F0Mx"))
        #expect(!smc.readKeys.contains("F1Mx"))
        #expect(first.fans == [
            Fan(id: 0, rpm: 1500, maximumRPM: 6000),
            Fan(id: 1, rpm: 1600, maximumRPM: 6500),
        ])
        #expect(second.fans == first.fans)
    }

    @Test func menuBarDemandSkipsGPUTemperaturesAndFans() throws {
        let smc = makeSMC()
        var sampler = SensorsSampler(smc: smc)
        smc.readKeys.removeAll()

        let sampleRaw = sampler.sample(demand: .menuBar)
        let sample = try #require(sampleRaw)

        #expect(sample.cpuTemperature == Temperature(celsius: 45))
        #expect(sample.gpuTemperature == nil)
        #expect(sample.systemPower == Power(watts: 18.5))
        #expect(sample.fans.isEmpty)
        #expect(!smc.readKeys.contains { $0.hasPrefix("Tg") || $0.hasPrefix("F") })
    }

    @Test func fullDemandRefreshesStaleGPUTemperaturesThenBatches() throws {
        let smc = makeSMC()
        var sampler = SensorsSampler(smc: smc)
        _ = sampler.sample(demand: .menuBar)

        smc.readKeys.removeAll()
        let openedRaw = sampler.sample(demand: .full)
        let opened = try #require(openedRaw)
        let firstGPUReads = smc.readKeys.filter { $0.hasPrefix("Tg") }
        #expect(firstGPUReads == ["Tg01", "Tg02", "Tg03", "Tg04"])
        #expect(opened.gpuTemperature == Temperature(celsius: 66))

        smc.readKeys.removeAll()
        _ = sampler.sample(demand: .full)
        let batchedGPUReads = smc.readKeys.filter { $0.hasPrefix("Tg") }
        #expect(batchedGPUReads == ["Tg01"])
    }

    @Test func noneDemandSkipsReadsAndMarksTemperaturesStale() throws {
        let smc = makeSMC()
        var sampler = SensorsSampler(smc: smc)
        _ = sampler.sample(demand: .menuBar)

        smc.readKeys.removeAll()
        let noneSample = sampler.sample(demand: .none)
        #expect(noneSample == nil)
        #expect(smc.readKeys.isEmpty)

        let resumed = sampler.sample(demand: .menuBar)
        _ = try #require(resumed)
        let cpuReads = smc.readKeys.filter { $0.hasPrefix("Tp") || $0.hasPrefix("Te") }
        #expect(cpuReads == ["Tp01", "Tp02", "Te01", "Te02"])
    }
}

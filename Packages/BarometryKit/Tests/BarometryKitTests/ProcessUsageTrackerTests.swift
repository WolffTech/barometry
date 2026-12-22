// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation
import Testing
@testable import BarometryKit

struct ProcessUsageTrackerTests {
    private let start = ContinuousClock.now
    private let unnamed = AppIdentity(name: "", bundleURL: nil)

    private func reading(
        _ pid: Int32,
        owner: Int32? = nil,
        startTime: UInt64 = 1,
        cpuSeconds: Double = 0,
        joules: Double = 0,
        megabytes: UInt64 = 0
    ) -> ProcessReading {
        ProcessReading(
            pid: pid,
            owner: owner ?? pid,
            startTime: startTime,
            cpuTime: UInt64(cpuSeconds * 1e9),
            energy: UInt64(joules * 1e9),
            memory: megabytes * 1_000_000
        )
    }

    @Test func firstReadingHasNoUsage() {
        var tracker = ProcessUsageTracker()

        let result = tracker.update([reading(1)], at: start) { _, _ in unnamed }

        #expect(result == nil)
    }

    @Test func ranksEachMeasureOverElapsedTime() throws {
        var tracker = ProcessUsageTracker()
        _ = tracker.update([reading(1), reading(2), reading(3)], at: start) { _, _ in unnamed }

        let result = tracker.update(
            [
                reading(1, cpuSeconds: 3, joules: 1, megabytes: 100),
                reading(2, cpuSeconds: 1, joules: 4, megabytes: 300),
                reading(3, cpuSeconds: 0.2, joules: 2, megabytes: 200),
            ],
            at: start + .seconds(2)
        ) { owner, _ in AppIdentity(name: "p\(owner)", bundleURL: nil) }

        let top = try #require(result)
        #expect(top.byCPU.map(\.id) == [1, 2, 3])
        #expect(top.byCPU.first?.cpu == CPUUsage(cores: 1.5))
        #expect(top.byCPU.first?.app.name == "p1")
        #expect(top.byMemory.map(\.id) == [2, 3, 1])
        #expect(top.byPower.map(\.id) == [2, 3, 1])
        #expect(top.byPower.first?.power == Power(watts: 2))
    }

    @Test func readingTooSoonKeepsTheEarlierBaseline() throws {
        var tracker = ProcessUsageTracker()
        _ = tracker.update([reading(1)], at: start) { _, _ in unnamed }

        let tooSoon = tracker.update([reading(1, cpuSeconds: 0.01)], at: start + .milliseconds(10)) { _, _ in unnamed }
        let later = tracker.update([reading(1, cpuSeconds: 1)], at: start + .seconds(1)) { _, _ in unnamed }

        #expect(tooSoon == nil)
        #expect(try #require(later).byCPU.first?.cpu == CPUUsage(cores: 1))
    }

    @Test func skipsNewAndReusedProcessIDs() throws {
        var tracker = ProcessUsageTracker()
        _ = tracker.update([reading(1, startTime: 10)], at: start) { _, _ in unnamed }

        let result = tracker.update(
            [reading(1, startTime: 20, cpuSeconds: 5), reading(2, cpuSeconds: 5)],
            at: start + .seconds(1)
        ) { _, _ in unnamed }

        #expect(try #require(result).byCPU.isEmpty)
    }

    @Test func keepsTheBusiestFewAndNamesOnlyThose() throws {
        var tracker = ProcessUsageTracker()
        let pids = Array(Int32(1)...10)
        _ = tracker.update(pids.map { reading($0) }, at: start) { _, _ in unnamed }
        var named: Set<Int32> = []

        let result = tracker.update(
            pids.map { reading($0, cpuSeconds: Double($0), joules: Double($0), megabytes: UInt64($0)) },
            at: start + .seconds(1)
        ) { owner, _ in
            named.insert(owner)
            return unnamed
        }

        #expect(try #require(result).byCPU.map(\.id) == [10, 9, 8, 7])
        #expect(named == [10, 9, 8, 7])
    }

    @Test func sumsEachAppsProcesses() throws {
        var tracker = ProcessUsageTracker()
        let earlier = [reading(1), reading(2, owner: 1), reading(3, owner: 1), reading(4)]
        _ = tracker.update(earlier, at: start) { _, _ in unnamed }
        var identified: [Int32] = []

        let result = tracker.update(
            [
                reading(1, cpuSeconds: 0.5, joules: 1, megabytes: 100),
                reading(2, owner: 1, cpuSeconds: 1, joules: 2, megabytes: 300),
                reading(3, owner: 1, cpuSeconds: 1.5, joules: 3, megabytes: 400),
                reading(4, cpuSeconds: 2, joules: 5, megabytes: 500),
            ],
            at: start + .seconds(1)
        ) { owner, _ in
            identified.append(owner)
            return AppIdentity(name: "p\(owner)", bundleURL: nil)
        }

        let top = try #require(result)
        #expect(top.byCPU.map(\.id) == [1, 4])
        #expect(top.byCPU.first?.cpu == CPUUsage(cores: 3))
        #expect(top.byMemory.first?.memory == ByteCount(bytes: 800_000_000))
        #expect(top.byPower.first?.power == Power(watts: 6))
        #expect(top.byCPU.first?.app.name == "p1")
        #expect(identified.sorted() == [1, 4])
    }

    @Test func namesTheOutermostAppInThePath() {
        let helper = AppIdentity(
            executablePath: "/Applications/Microsoft Edge.app/Contents/Frameworks/Microsoft Edge Framework.framework/Helpers/"
                + "Microsoft Edge Helper (Renderer).app/Contents/MacOS/Microsoft Edge Helper (Renderer)"
        )
        let tool = AppIdentity(executablePath: "/opt/homebrew/bin/claude")

        #expect(helper.name == "Microsoft Edge")
        #expect(helper.bundleURL?.path(percentEncoded: false) == "/Applications/Microsoft Edge.app/")
        #expect(tool == AppIdentity(name: "claude", bundleURL: nil))
    }

    @Test func formatsUsageAboveOneCore() {
        #expect(CPUUsage(cores: 1.43).formatted(locale: Locale(identifier: "en_US")) == "143.0%")
        #expect(CPUUsage(cores: 0.061).formatted(locale: Locale(identifier: "en_US")) == "6.1%")
    }

    @Test func topSelectionHandlesFewerThanCountItems() {
        struct Item: Equatable {
            let id: Int
            let score: Int
        }

        #expect(ProcessUsageTracker.top(4, from: [Item](), by: \.score).isEmpty)
        #expect(ProcessUsageTracker.top(0, from: [Item(id: 1, score: 10)], by: \.score).isEmpty)

        let few = [Item(id: 1, score: 20), Item(id: 2, score: 50), Item(id: 3, score: 30)]
        #expect(ProcessUsageTracker.top(4, from: few, by: \.score).map(\.id) == [2, 3, 1])
    }

    @Test func topSelectionHandlesExactCountItems() throws {
        var tracker = ProcessUsageTracker()
        let pids = Array(Int32(1)...Int32(ProcessUsageTracker.count))
        _ = tracker.update(pids.map { reading($0) }, at: start) { _, _ in unnamed }

        let result = tracker.update(
            [
                reading(1, cpuSeconds: 2, joules: 4, megabytes: 100),
                reading(2, cpuSeconds: 4, joules: 1, megabytes: 300),
                reading(3, cpuSeconds: 1, joules: 3, megabytes: 400),
                reading(4, cpuSeconds: 3, joules: 2, megabytes: 200),
            ],
            at: start + .seconds(1)
        ) { owner, _ in AppIdentity(name: "p\(owner)", bundleURL: nil) }

        let top = try #require(result)
        #expect(top.byCPU.map(\.id) == [2, 4, 1, 3])
        #expect(top.byMemory.map(\.id) == [3, 2, 4, 1])
        #expect(top.byPower.map(\.id) == [1, 3, 4, 2])
    }

    @Test func topSelectionPreservesInputOrderAcrossTies() {
        struct Item: Equatable {
            let id: Int
            let score: Int
        }

        let allTied = (1...6).map { Item(id: $0, score: 5) }
        #expect(ProcessUsageTracker.top(4, from: allTied, by: \.score).map(\.id) == [1, 2, 3, 4])

        let mixedTies = [
            Item(id: 1, score: 5),
            Item(id: 2, score: 10),
            Item(id: 3, score: 5),
            Item(id: 4, score: 10),
            Item(id: 5, score: 5),
            Item(id: 6, score: 2),
            Item(id: 7, score: 5),
        ]
        let expected = Array(mixedTies.sorted { $0.score > $1.score }.prefix(4))
        #expect(ProcessUsageTracker.top(4, from: mixedTies, by: \.score) == expected)
        #expect(expected.map(\.id) == [2, 4, 1, 3])
    }

    @Test func trackerHandlesTiesAcrossCutoff() throws {
        var tracker = ProcessUsageTracker()
        let pids = Array(Int32(1)...8)
        _ = tracker.update(pids.map { reading($0) }, at: start) { _, _ in unnamed }
        var named: Set<Int32> = []

        let result = tracker.update(
            [
                reading(1, cpuSeconds: 10, joules: 1, megabytes: 10),
                reading(2, cpuSeconds: 5, joules: 1, megabytes: 10),
                reading(3, cpuSeconds: 5, joules: 1, megabytes: 10),
                reading(4, cpuSeconds: 5, joules: 1, megabytes: 10),
                reading(5, cpuSeconds: 5, joules: 1, megabytes: 10),
                reading(6, cpuSeconds: 5, joules: 1, megabytes: 10),
                reading(7, cpuSeconds: 1, joules: 1, megabytes: 10),
                reading(8, cpuSeconds: 0, joules: 1, megabytes: 10),
            ],
            at: start + .seconds(1)
        ) { owner, _ in
            named.insert(owner)
            return AppIdentity(name: "p\(owner)", bundleURL: nil)
        }

        let top = try #require(result)
        #expect(top.byCPU.count == ProcessUsageTracker.count)
        #expect(top.byCPU.first?.id == 1)
        #expect(top.byCPU.dropFirst().allSatisfy { $0.cpu == CPUUsage(cores: 5) })
        let selectedIDs = Set(top.byCPU.map(\.id) + top.byMemory.map(\.id) + top.byPower.map(\.id))
        #expect(named == selectedIDs)
    }

    @Test func processIDsIncludesCurrentProcessAndFiltersByUID() {
        let pids = ProcessSampler.processIDs()

        #expect(pids.contains(getpid()))
        #expect(pids.allSatisfy { $0 > 0 })
    }
}

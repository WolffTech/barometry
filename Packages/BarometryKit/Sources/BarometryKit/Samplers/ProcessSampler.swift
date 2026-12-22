// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Foundation

/// Reads every process the user can see with `proc_pid_rusage` and groups them by the app
/// responsible for them. A full pass takes a few milliseconds, so the monitor runs it only
/// while process lists are on screen.
struct ProcessSampler {
    private struct ProcessKey: Hashable {
        let pid: pid_t
        let startTime: UInt64
    }

    private var tracker = ProcessUsageTracker()
    private var ownerCache: [ProcessKey: pid_t] = [:]
    private var identityCache: [ProcessKey: AppIdentity] = [:]
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    /// Returns nil on the first call, since usage needs two readings.
    mutating func sample() -> TopApps? {
        let pids = Self.processIDs()
        var readings: [ProcessReading] = []
        readings.reserveCapacity(pids.count)
        var liveStartTimes: [pid_t: UInt64] = [:]
        liveStartTimes.reserveCapacity(pids.count)

        for pid in pids {
            guard let reading = reading(pid) else { continue }
            readings.append(reading)
            liveStartTimes[reading.pid] = reading.startTime
        }

        Self.prune(&ownerCache, keeping: liveStartTimes)
        Self.prune(&identityCache, keeping: liveStartTimes)

        return tracker.update(readings, at: .now) { owner, member in
            guard let startTime = liveStartTimes[owner] else {
                return Self.identify(owner: owner, member: member)
            }
            let key = ProcessKey(pid: owner, startTime: startTime)
            if let cached = identityCache[key] {
                return cached
            }
            let identity = Self.identify(owner: owner, member: member)
            identityCache[key] = identity
            return identity
        }
    }

    mutating func reset() {
        tracker.reset()
        ownerCache.removeAll()
        identityCache.removeAll()
    }

    static func processIDs() -> [pid_t] {
        let uid = getuid()
        let estimatedBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard estimatedBytes > 0 else { return [] }
        let stride = MemoryLayout<pid_t>.stride
        var capacity = Int(estimatedBytes) / stride + 32
        for attempt in 0..<4 {
            var pids = [pid_t](repeating: 0, count: capacity)
            let bufferSize = Int32(clamping: capacity * stride)
            let filledBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, bufferSize)
            guard filledBytes > 0 else { return [] }
            if filledBytes < bufferSize || attempt == 3 {
                return Array(pids.prefix(Int(filledBytes) / stride))
            }
            capacity *= 2
        }
        return []
    }

    private mutating func reading(_ pid: pid_t) -> ProcessReading? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { return nil }
        let startTime = info.ri_proc_start_abstime
        let key = ProcessKey(pid: pid, startTime: startTime)
        let owner: pid_t
        if let cached = ownerCache[key] {
            owner = cached
        } else {
            owner = Self.responsibleProcess(pid) ?? pid
            ownerCache[key] = owner
        }
        // CPU times are in Mach absolute time units, which aren't nanoseconds on Apple silicon.
        let cpuTicks = info.ri_user_time + info.ri_system_time
        return ProcessReading(
            pid: pid,
            owner: owner,
            startTime: startTime,
            cpuTime: cpuTicks * UInt64(timebase.numer) / UInt64(timebase.denom),
            energy: info.ri_energy_nj,
            memory: info.ri_phys_footprint
        )
    }

    private static func identify(owner: pid_t, member: pid_t) -> AppIdentity {
        AppIdentity(executablePath: path(owner) ?? path(member) ?? name(member))
    }

    private static func prune<Value>(
        _ cache: inout [ProcessKey: Value],
        keeping liveStartTimes: [pid_t: UInt64]
    ) {
        var stale: [ProcessKey] = []
        for key in cache.keys where liveStartTimes[key.pid] != key.startTime {
            stale.append(key)
        }
        for key in stale {
            cache.removeValue(forKey: key)
        }
    }

    /// Looked up at runtime, since it's private to macOS. It's what Activity Monitor uses to
    /// count helpers, such as Safari's WebContent processes, toward their app.
    private static let responsibilityLookup: (@convention(c) (pid_t) -> pid_t)? = {
        // -2 is RTLD_DEFAULT, which Swift doesn't import.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsibleProcess(_ pid: pid_t) -> pid_t? {
        guard let owner = responsibilityLookup?(pid), owner > 0 else { return nil }
        return owner
    }

    private static func path(_ pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The short name from `proc_name`, for when the path can't be read.
    private static func name(_ pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 64)
        proc_name(pid, &name, UInt32(name.count))
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

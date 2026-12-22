// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Dispatch
import Synchronization
import SystemConfiguration

/// Measures traffic on a chosen interface, or on the primary one (carrying the default route).
struct NetworkSampler {
    struct RawReading: Equatable {
        let counters: NetworkCounters
        let ipv4: in_addr_t?
    }

    private let primaryInterfaceMonitor = PrimaryInterfaceMonitor()
    private var tracker = NetworkRateTracker()
    private var buffer: [UInt8] = []
    private var cachedInterface: (name: String, index: UInt32)?
    private var cachedAddress: (raw: in_addr_t, formatted: String)?

    /// Returns nil on the first call, after the interface changes, and while it's offline.
    mutating func sample(interface preferred: String?) -> NetworkSample? {
        guard let interface = preferred ?? primaryInterfaceMonitor.current,
              let reading = read(interface)
        else {
            tracker.reset()
            return nil
        }
        return tracker.update(interface: interface, counters: reading.counters, address: reading.address, at: .now)
    }

    /// Nil if the interface has no counters, such as when it's gone.
    mutating func read(_ interface: String) -> (counters: NetworkCounters, address: String?)? {
        if let cachedInterface, cachedInterface.name == interface,
           let reading = readInterface(name: interface, index: cachedInterface.index) {
            return (reading.counters, formattedAddress(reading.ipv4))
        }
        cachedInterface = nil
        let index = interface.withCString { if_nametoindex($0) }
        guard index != 0, let reading = readInterface(name: interface, index: index) else { return nil }
        cachedInterface = (interface, index)
        return (reading.counters, formattedAddress(reading.ipv4))
    }

    private mutating func readInterface(name: String, index: UInt32) -> RawReading? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        if buffer.isEmpty {
            var needed = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &needed, nil, 0) == 0, needed > 0 else { return nil }
            buffer = [UInt8](repeating: 0, count: needed)
        }

        var length = buffer.count
        if sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) != 0 {
            guard errno == ENOMEM else { return nil }
            var needed = 0
            guard sysctl(&mib, UInt32(mib.count), nil, &needed, nil, 0) == 0, needed > 0 else { return nil }
            buffer = [UInt8](repeating: 0, count: needed)
            length = buffer.count
            guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }
        }

        return buffer.withUnsafeBytes { raw in
            Self.parseInterfaceMessages(UnsafeRawBufferPointer(rebasing: raw.prefix(length)), expectedInterface: name)
        }
    }

    private mutating func formattedAddress(_ raw: in_addr_t?) -> String? {
        guard let raw else {
            cachedAddress = nil
            return nil
        }
        if let cachedAddress, cachedAddress.raw == raw {
            return cachedAddress.formatted
        }
        let formatted = Self.formatIPv4(raw)
        cachedAddress = (raw, formatted)
        return formatted
    }

    static func parseInterfaceMessages(_ buffer: UnsafeRawBufferPointer, expectedInterface: String) -> RawReading? {
        let ifMsgSize = MemoryLayout<if_msghdr2>.stride
        let ifaMsgSize = MemoryLayout<ifa_msghdr>.stride
        let sockaddrInSize = MemoryLayout<sockaddr_in>.stride
        let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8

        var counters: NetworkCounters?
        var ipv4: in_addr_t?
        var offset = 0

        while offset + 4 <= buffer.count {
            let messageLength = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            guard messageLength >= 4, offset + messageLength <= buffer.count else { break }
            let messageEnd = offset + messageLength
            let messageType = Int32(buffer[offset + 3])

            switch messageType {
            case RTM_IFINFO2 where messageLength >= ifMsgSize:
                let header = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard let sdlOffset = sockaddrOffset(
                    in: buffer,
                    start: offset + ifMsgSize,
                    end: messageEnd,
                    addrs: header.ifm_addrs,
                    target: RTA_IFP
                ),
                    sdlOffset + sdlDataOffset <= messageEnd,
                    Int32(buffer[sdlOffset + 1]) == AF_LINK
                else { return nil }
                let nameLength = Int(buffer[sdlOffset + 5])
                let nameStart = sdlOffset + sdlDataOffset
                guard nameStart + nameLength <= messageEnd,
                      expectedInterface.utf8.elementsEqual(buffer[nameStart..<(nameStart + nameLength)])
                else { return nil }
                counters = NetworkCounters(received: header.ifm_data.ifi_ibytes, sent: header.ifm_data.ifi_obytes)

            case RTM_NEWADDR where ipv4 == nil && messageLength >= ifaMsgSize:
                let header = buffer.loadUnaligned(fromByteOffset: offset, as: ifa_msghdr.self)
                if let ifaOffset = sockaddrOffset(
                    in: buffer,
                    start: offset + ifaMsgSize,
                    end: messageEnd,
                    addrs: header.ifam_addrs,
                    target: RTA_IFA
                ),
                    ifaOffset + sockaddrInSize <= messageEnd,
                    Int32(buffer[ifaOffset + 1]) == AF_INET {
                    let sin = buffer.loadUnaligned(fromByteOffset: ifaOffset, as: sockaddr_in.self)
                    ipv4 = sin.sin_addr.s_addr
                }

            default:
                break
            }

            offset = messageEnd
        }

        return counters.map { RawReading(counters: $0, ipv4: ipv4) }
    }

    static func formatIPv4(_ address: in_addr_t) -> String {
        let hostOrder = UInt32(bigEndian: address)
        return "\(hostOrder >> 24).\((hostOrder >> 16) & 0xFF).\((hostOrder >> 8) & 0xFF).\(hostOrder & 0xFF)"
    }

    private static func sockaddrOffset(
        in buffer: UnsafeRawBufferPointer,
        start: Int,
        end: Int,
        addrs: Int32,
        target: Int32
    ) -> Int? {
        guard addrs & target != 0 else { return nil }
        var cursor = start
        var bit: Int32 = 1
        while bit <= target {
            if addrs & bit != 0 {
                guard cursor + 2 <= end else { return nil }
                if bit == target {
                    return cursor
                }
                let length = Int(buffer[cursor])
                cursor += length > 0 ? ((length + 3) & ~3) : 4
            }
            bit <<= 1
        }
        return nil
    }
}

private final class PrimaryInterfaceMonitor {
    private static let keys: [String] = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]

    private final class State: Sendable {
        let interface = Mutex<String?>(nil)
    }

    private let state = State()
    private let queue = DispatchQueue(label: "tech.wolff.barometry.network-monitor", qos: .utility)
    private let store: SCDynamicStore?
    private let isMonitoring: Bool

    init() {
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(state).toOpaque(),
            retain: { info in
                UnsafeRawPointer(Unmanaged<State>.fromOpaque(info).retain().toOpaque())
            },
            release: { info in
                Unmanaged<State>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { store, _, info in
            guard let info else { return }
            let state = Unmanaged<State>.fromOpaque(info).takeUnretainedValue()
            let primary = PrimaryInterfaceMonitor.readPrimaryInterface(from: store)
            state.interface.withLock { $0 = primary }
        }
        let store = SCDynamicStoreCreate(nil, "Barometry" as CFString, callback, &context)
        self.store = store
        guard let store else {
            isMonitoring = false
            return
        }
        let subscribed = SCDynamicStoreSetNotificationKeys(store, Self.keys as CFArray, nil)
        let initial = Self.readPrimaryInterface(from: store)
        state.interface.withLock { $0 = initial }
        isMonitoring = subscribed && SCDynamicStoreSetDispatchQueue(store, queue)
    }

    deinit {
        if let store {
            SCDynamicStoreSetDispatchQueue(store, nil)
        }
    }

    var current: String? {
        if isMonitoring {
            return state.interface.withLock { $0 }
        }
        return store.flatMap(Self.readPrimaryInterface(from:))
    }

    private static func readPrimaryInterface(from store: SCDynamicStore) -> String? {
        for key in keys {
            if let global = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let interface = global["PrimaryInterface"] as? String {
                return interface
            }
        }
        return nil
    }
}

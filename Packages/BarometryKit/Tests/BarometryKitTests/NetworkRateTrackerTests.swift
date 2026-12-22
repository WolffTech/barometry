// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Darwin
import Testing
@testable import BarometryKit

struct NetworkRateTrackerTests {
    private let start = ContinuousClock.now

    @Test func firstReadingHasNoRate() {
        var tracker = NetworkRateTracker()

        let first = tracker.update(interface: "en0", counters: NetworkCounters(received: 0, sent: 0), at: start)

        #expect(first == nil)
    }

    @Test func dividesByteDeltasByElapsedTime() throws {
        var tracker = NetworkRateTracker()
        _ = tracker.update(interface: "en0", counters: NetworkCounters(received: 1_000, sent: 500), at: start)

        let result = tracker.update(interface: "en0", counters: NetworkCounters(received: 5_000, sent: 1_500), at: start + .seconds(2))

        let sample = try #require(result)
        #expect(sample.download == ByteRate(bytesPerSecond: 2_000))
        #expect(sample.upload == ByteRate(bytesPerSecond: 500))
    }

    @Test func handlesCounterWraparound() throws {
        var tracker = NetworkRateTracker()
        _ = tracker.update(interface: "en0", counters: NetworkCounters(received: .max - 999, sent: 0), at: start)

        let result = tracker.update(interface: "en0", counters: NetworkCounters(received: 1_000, sent: 0), at: start + .seconds(1))

        // 1,000 bytes before the wrap, 1,000 after.
        let sample = try #require(result)
        #expect(sample.download == ByteRate(bytesPerSecond: 2_000))
    }

    @Test func tracksCountersAbove32BitBoundary() throws {
        var tracker = NetworkRateTracker()
        let base = UInt64(UInt32.max) + 100
        _ = tracker.update(interface: "en0", counters: NetworkCounters(received: base, sent: base), at: start)

        let result = tracker.update(interface: "en0", counters: NetworkCounters(received: base + 4_000, sent: base + 1_000), at: start + .seconds(2))

        let sample = try #require(result)
        #expect(sample.download == ByteRate(bytesPerSecond: 2_000))
        #expect(sample.upload == ByteRate(bytesPerSecond: 500))
    }

    @Test func restartsWhenInterfaceChanges() throws {
        var tracker = NetworkRateTracker()
        _ = tracker.update(interface: "en0", counters: NetworkCounters(received: 1_000_000, sent: 0), at: start)

        let afterSwitch = tracker.update(interface: "en1", counters: NetworkCounters(received: 10, sent: 0), at: start + .seconds(1))
        let next = tracker.update(interface: "en1", counters: NetworkCounters(received: 110, sent: 0), at: start + .seconds(2))

        #expect(afterSwitch == nil)
        let sample = try #require(next)
        #expect(sample.interface == "en1")
        #expect(sample.download == ByteRate(bytesPerSecond: 100))
    }

    @Test func formatsIPv4FromNetworkByteOrder() {
        #expect(NetworkSampler.formatIPv4(UInt32(0x7F00_0001).bigEndian) == "127.0.0.1")
        #expect(NetworkSampler.formatIPv4(UInt32(0xC0A8_012A).bigEndian) == "192.168.1.42")
        #expect(NetworkSampler.formatIPv4(0) == "0.0.0.0")
        #expect(NetworkSampler.formatIPv4(UInt32.max) == "255.255.255.255")
    }

    @Test func parsesInterfaceInfoAndIPv4FromRoutingMessages() throws {
        let ipv4 = UInt32(0x0A00_0105).bigEndian
        let received: UInt64 = UInt64(UInt32.max) + 12_345
        let sent: UInt64 = UInt64(UInt32.max) + 67_890
        let payload = Self.routingBuffer(interface: "en0", received: received, sent: sent, ipv4: ipv4)

        let parsed = payload.withUnsafeBytes {
            NetworkSampler.parseInterfaceMessages($0, expectedInterface: "en0")
        }

        let reading = try #require(parsed)
        #expect(reading.counters == NetworkCounters(received: received, sent: sent))
        #expect(reading.ipv4 == ipv4)
    }

    @Test func rejectsMismatchedInterfaceNameInRoutingMessage() {
        let payload = Self.routingBuffer(interface: "en1", received: 100, sent: 200, ipv4: nil)

        let parsed = payload.withUnsafeBytes {
            NetworkSampler.parseInterfaceMessages($0, expectedInterface: "en0")
        }

        #expect(parsed == nil)
    }

    @Test func readsLoopbackInterfaceThroughSysctl() throws {
        var sampler = NetworkSampler()

        let firstReading = sampler.read("lo0")
        let secondReading = sampler.read("lo0")
        let missingReading = sampler.read("barometry_missing0")

        let first = try #require(firstReading)
        let second = try #require(secondReading)
        #expect(first.address == "127.0.0.1")
        #expect(second.address == "127.0.0.1")
        #expect(missingReading == nil)
    }

    private static func routingBuffer(interface: String, received: UInt64, sent: UInt64, ipv4: in_addr_t?) -> [UInt8] {
        var bytes: [UInt8] = []

        let sdlDataOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) ?? 8
        let nameBytes = Array(interface.utf8)
        let sdlLength = sdlDataOffset + nameBytes.count
        let sdlPaddedLength = (sdlLength + 3) & ~3
        var sdl = [UInt8](repeating: 0, count: sdlPaddedLength)
        sdl[0] = UInt8(sdlLength)
        sdl[1] = UInt8(AF_LINK)
        sdl[5] = UInt8(nameBytes.count)
        for (offset, byte) in nameBytes.enumerated() {
            sdl[sdlDataOffset + offset] = byte
        }

        var ifMsg = if_msghdr2()
        ifMsg.ifm_msglen = UInt16(MemoryLayout<if_msghdr2>.stride + sdl.count)
        ifMsg.ifm_version = UInt8(RTM_VERSION)
        ifMsg.ifm_type = UInt8(RTM_IFINFO2)
        ifMsg.ifm_addrs = RTA_IFP
        ifMsg.ifm_data.ifi_ibytes = received
        ifMsg.ifm_data.ifi_obytes = sent
        withUnsafeBytes(of: ifMsg) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: sdl)

        if let ipv4 {
            let netmask: [UInt8] = [8, UInt8(AF_INET), 0, 0, 255, 255, 255, 0]
            var sin = sockaddr_in()
            sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.stride)
            sin.sin_family = sa_family_t(AF_INET)
            sin.sin_addr = in_addr(s_addr: ipv4)

            var ifaMsg = ifa_msghdr()
            ifaMsg.ifam_msglen = UInt16(MemoryLayout<ifa_msghdr>.stride + netmask.count + MemoryLayout<sockaddr_in>.stride)
            ifaMsg.ifam_version = UInt8(RTM_VERSION)
            ifaMsg.ifam_type = UInt8(RTM_NEWADDR)
            ifaMsg.ifam_addrs = RTA_NETMASK | RTA_IFA
            withUnsafeBytes(of: ifaMsg) { bytes.append(contentsOf: $0) }
            bytes.append(contentsOf: netmask)
            withUnsafeBytes(of: sin) { bytes.append(contentsOf: $0) }
        }

        return bytes
    }
}

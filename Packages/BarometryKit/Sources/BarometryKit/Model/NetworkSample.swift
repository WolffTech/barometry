// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

/// Cumulative byte counters for one interface.
public struct NetworkCounters: Equatable, Sendable {
    public var received: UInt64
    public var sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }
}

public struct NetworkSample: Equatable, Sendable {
    /// BSD interface name, such as "en0".
    public let interface: String
    public let upload: ByteRate
    public let download: ByteRate
    /// IPv4 address, or nil when the interface has none.
    public let address: String?

    public init(interface: String, upload: ByteRate, download: ByteRate, address: String? = nil) {
        self.interface = interface
        self.upload = upload
        self.download = download
        self.address = address
    }
}

/// Turns successive counter readings into rates.
struct NetworkRateTracker {
    private var previous: (interface: String, counters: NetworkCounters, time: ContinuousClock.Instant)?

    /// Returns nil for the first reading, and after the primary interface changes,
    /// because counters from different interfaces can't be compared.
    mutating func update(
        interface: String,
        counters: NetworkCounters,
        address: String? = nil,
        at time: ContinuousClock.Instant
    ) -> NetworkSample? {
        defer { previous = (interface, counters, time) }
        guard let previous, previous.interface == interface else { return nil }
        let elapsed = (time - previous.time).seconds
        guard elapsed > 0 else { return nil }
        return NetworkSample(
            interface: interface,
            upload: ByteRate(bytesPerSecond: Double(counters.sent &- previous.counters.sent) / elapsed),
            download: ByteRate(bytesPerSecond: Double(counters.received &- previous.counters.received) / elapsed),
            address: address
        )
    }

    mutating func reset() {
        previous = nil
    }
}

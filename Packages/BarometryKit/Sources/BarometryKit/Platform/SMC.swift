// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import IOKit

/// Read-only client for the System Management Controller, which exposes temperatures,
/// fan speeds, and power readings as four-character keys. Undocumented; key names vary by chip.
final class SMC {
    enum DataType {
        static let flt: UInt32 = SMC.fourCC("flt ")
        static let ui8: UInt32 = SMC.fourCC("ui8 ")
        static let ui16: UInt32 = SMC.fourCC("ui16")
        static let ui32: UInt32 = SMC.fourCC("ui32")
        static let sp78: UInt32 = SMC.fourCC("sp78")
        static let fpe2: UInt32 = SMC.fourCC("fpe2")
    }

    private static let keyCountKey: UInt32 = fourCC("#KEY")

    struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var attributes: UInt8 = 0
    }

    private let connection: io_connect_t
    private var keyInfoCache: [UInt32: KeyInfo] = [:]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var connection = io_connect_t()
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        self.connection = connection
    }

    deinit {
        IOServiceClose(connection)
    }

    /// Every key the SMC reports. Enumerating takes a few thousand calls, so do it once.
    func allKeyCodes() -> [UInt32] {
        guard let count = readInteger(Self.keyCountKey) else { return [] }
        return (0..<UInt32(count)).compactMap { index in
            var input = Param()
            input.command = Command.keyAtIndex.rawValue
            input.data32 = index
            return call(&input)?.key
        }
    }

    func allKeys() -> [String] {
        allKeyCodes().map(Self.string(fromFourCC:))
    }

    /// Reads a key as a number, decoding the SMC's numeric data types.
    func number(_ key: UInt32) -> Double? {
        guard let info = info(key), let output = readRaw(key, dataSize: info.dataSize) else { return nil }
        let count = min(Int(info.dataSize), 32)
        return withUnsafeBytes(of: output.bytes) { raw in
            Self.decode(UnsafeRawBufferPointer(rebasing: raw.prefix(count)), type: info.dataType)
        }
    }

    func number(_ key: String) -> Double? {
        number(Self.fourCC(key))
    }

    func dataTypeCode(_ key: UInt32) -> UInt32? {
        info(key)?.dataType
    }

    func dataType(_ key: String) -> String? {
        dataTypeCode(Self.fourCC(key)).map(Self.string(fromFourCC:))
    }

    // MARK: Decoding

    static func decode(_ bytes: UnsafeRawBufferPointer, type: UInt32) -> Double? {
        switch type {
        case DataType.flt where bytes.count >= 4:
            // Apple Silicon floats are little-endian.
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case DataType.ui8, DataType.ui16, DataType.ui32:
            return decodeInteger(bytes).map { Double($0) }
        case DataType.sp78 where bytes.count >= 2:
            // Signed 7.8 fixed point, big-endian.
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case DataType.fpe2 where bytes.count >= 2:
            // Unsigned 14.2 fixed point, big-endian.
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        default:
            return nil
        }
    }

    static func decode(_ bytes: [UInt8], type: String) -> Double? {
        guard type.utf8.count == 4 else { return nil }
        return bytes.withUnsafeBytes { decode($0, type: fourCC(type)) }
    }

    /// Big-endian unsigned integer.
    static func decodeInteger(_ bytes: UnsafeRawBufferPointer) -> UInt64? {
        guard !bytes.isEmpty, bytes.count <= 8 else { return nil }
        var value: UInt64 = 0
        for byte in bytes {
            value = value << 8 | UInt64(byte)
        }
        return value
    }

    static func decodeInteger(_ bytes: [UInt8]) -> UInt64? {
        bytes.withUnsafeBytes { decodeInteger($0) }
    }

    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    static func string(fromFourCC code: UInt32) -> String {
        var bigEndian = code.bigEndian
        return withUnsafeBytes(of: &bigEndian) { String(decoding: $0, as: UTF8.self) }
    }

    // MARK: Driver calls

    private enum Command: UInt8 {
        case readKey = 5
        case keyAtIndex = 8
        case keyInfo = 9
    }

    /// Mirrors the driver's `SMCKeyData_t` (80 bytes). Explicit padding keeps Swift from
    /// packing later fields into `KeyInfo`'s tail padding, which C doesn't do.
    private struct Param {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var powerLimits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var keyInfo = KeyInfo()
        var keyInfoPadding: (UInt8, UInt8, UInt8) = (0, 0, 0)
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private func info(_ key: UInt32) -> KeyInfo? {
        if let cached = keyInfoCache[key] {
            return cached
        }
        var input = Param()
        input.key = key
        input.command = Command.keyInfo.rawValue
        guard let info = call(&input)?.keyInfo else { return nil }
        keyInfoCache[key] = info
        return info
    }

    private func readInteger(_ key: UInt32) -> UInt64? {
        guard let info = info(key), let output = readRaw(key, dataSize: info.dataSize) else { return nil }
        let count = min(Int(info.dataSize), 32)
        return withUnsafeBytes(of: output.bytes) { raw in
            Self.decodeInteger(UnsafeRawBufferPointer(rebasing: raw.prefix(count)))
        }
    }

    private func readRaw(_ key: UInt32, dataSize: UInt32) -> Param? {
        var input = Param()
        input.key = key
        input.keyInfo.dataSize = dataSize
        input.command = Command.readKey.rawValue
        return call(&input)
    }

    private func call(_ input: inout Param) -> Param? {
        assert(MemoryLayout<Param>.stride == 80, "SMC parameter struct must match the driver's layout")
        var output = Param()
        var outputSize = MemoryLayout<Param>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &output, &outputSize)
        return result == KERN_SUCCESS && output.result == 0 ? output : nil
    }
}

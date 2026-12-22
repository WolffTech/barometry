// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import IOKit
import Synchronization

/// Reads GPU utilization from the accelerator driver's `PerformanceStatistics`.
/// The keys are undocumented but need no entitlement.
enum GPUSampler {
    private static let service = AcceleratorService()

    static func sample() -> GPUSample? {
        service.statistics().flatMap(parse)
    }

    static func parse(_ statistics: [String: Any]) -> GPUSample? {
        guard let utilization = statistics["Device Utilization %"] as? Int else { return nil }
        return GPUSample(
            utilization: Percent(Double(utilization) / 100),
            memoryInUse: (statistics["In use system memory"] as? Int).map { ByteCount(bytes: Int64($0)) }
        )
    }
}

private final class AcceleratorService: Sendable {
    private let accelerator = Mutex<io_service_t>(IO_OBJECT_NULL)

    deinit {
        let handle = accelerator.withLock { handle -> io_service_t in
            let current = handle
            handle = IO_OBJECT_NULL
            return current
        }
        if handle != IO_OBJECT_NULL {
            IOObjectRelease(handle)
        }
    }

    func statistics() -> [String: Any]? {
        accelerator.withLock { handle in
            if handle == IO_OBJECT_NULL {
                handle = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
                guard handle != IO_OBJECT_NULL else { return nil }
            }
            guard let statistics = IORegistryEntryCreateCFProperty(handle, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            else {
                IOObjectRelease(handle)
                handle = IO_OBJECT_NULL
                return nil
            }
            return statistics
        }
    }
}

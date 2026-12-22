// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// What a menu bar widget draws. Equatable so unchanged widgets can skip re-rendering.
public enum MenuBarWidgetContent: Equatable, Sendable {
    /// Recent fractions in 0...1, oldest first, at most `graphBarCount` long.
    case graph([Double])
    /// A fill level in 0...1.
    case gauge(Double)
    /// Two right-aligned lines, optionally led by fixed glyphs such as arrows. Glyphs sit in their
    /// own column beside the label so they stay put as the values change width. `widthTemplate`
    /// is the widest expected value text, used to reserve width so the item doesn't shift.
    case lines(top: String, bottom: String, glyphs: LineGlyphs?, widthTemplate: String)
    /// Values with short labels above them, side by side.
    case readouts([Readout])
    /// A battery filled to its charge level, beside the time or state over the charge.
    case battery(BatteryIndicator)
    /// The Keep Awake cup.
    case keepAwake

    public static let graphBarCount = 20
    public static let graphPlotHeight = 14.0
    public static let graphMinimumBarHeight = 0.5
    public static let gaugeFillHeight = 14.0
    static let missing = "—"

    public func quantized(forScale scale: Double) -> MenuBarWidgetContent {
        let pixelScale = scale.isFinite && scale > 0 ? scale : 2
        switch self {
        case .graph(let values):
            return .graph(values.map { Self.quantizedGraphFraction($0, scale: pixelScale) })
        case .gauge(let fraction):
            return .gauge(Self.quantizedFraction(fraction, height: Self.gaugeFillHeight, scale: pixelScale))
        case .lines, .readouts, .battery, .keepAwake:
            return self
        }
    }

    private static func quantizedGraphFraction(_ value: Double, scale: Double) -> Double {
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        let height = max(clamped * graphPlotHeight, graphMinimumBarHeight)
        let pixels = (height * scale).rounded()
        return pixels / (graphPlotHeight * scale)
    }

    private static func quantizedFraction(_ value: Double, height: Double, scale: Double) -> Double {
        let clamped = value.isFinite ? min(max(value, 0), 1) : 0
        let steps = height * scale
        return (clamped * steps).rounded() / steps
    }

    static func make(
        module: MenuBarModule,
        style: MenuBarStyle,
        cpuHistory: some BidirectionalCollection<CPULoad>,
        gpuHistory: some BidirectionalCollection<Percent>,
        memory: MemorySample?,
        network: NetworkSample?,
        battery: BatterySample?,
        sensors: SensorSample?,
        temperatureUnit: TemperatureUnit,
        locale: Locale
    ) -> MenuBarWidgetContent {
        func percent(_ value: Percent?) -> Readout {
            Readout(label: module.label, value: value?.formatted(locale: locale) ?? missing, widthTemplate: "100%")
        }

        switch (module, style) {
        case (.cpu, .graphical):
            return .graph(cpuHistory.suffix(graphBarCount).map(\.total.fraction))
        case (.cpu, .text):
            return .readouts([percent(cpuHistory.last?.total)])
        case (.gpu, .graphical):
            return .graph(gpuHistory.suffix(graphBarCount).map(\.fraction))
        case (.gpu, .text):
            return .readouts([percent(gpuHistory.last)])
        case (.memory, .graphical):
            return .gauge(memory?.pressure.percent.fraction ?? 0)
        case (.memory, .text):
            return .readouts([percent(memory?.pressure.percent)])
        case (.network, _):
            return .lines(
                top: network?.upload.formatted(locale: locale) ?? missing,
                bottom: network?.download.formatted(locale: locale) ?? missing,
                glyphs: LineGlyphs(top: "↑", bottom: "↓"),
                widthTemplate: "888 KB/s"
            )
        case (.sensors, .graphical):
            return .lines(
                top: temperature(sensors, unit: temperatureUnit),
                bottom: power(sensors, locale: locale),
                glyphs: nil,
                widthTemplate: "88.8 W"
            )
        case (.sensors, .text):
            return .readouts([
                Readout(
                    label: "TEMP",
                    value: temperature(sensors, unit: temperatureUnit),
                    // Fahrenheit CPU temperatures usually run to three digits.
                    widthTemplate: temperatureUnit == .fahrenheit ? "188°" : "88°"
                ),
                Readout(label: "PWR", value: power(sensors, locale: locale), widthTemplate: "88.8 W"),
            ])
        case (.battery, .graphical):
            return .battery(battery.map { BatteryIndicator($0, locale: locale) } ?? .unavailable)
        case (.battery, .text):
            let charge = battery?.charge.formatted(locale: locale) ?? missing
            let isCharging = if case .charging = battery?.state { true } else { false }
            return .readouts([
                Readout(label: module.label, value: isCharging ? "⚡︎" + charge : charge, widthTemplate: "⚡︎100%"),
            ])
        case (.keepAwake, _):
            return .keepAwake
        }
    }

    private static func temperature(_ sensors: SensorSample?, unit: TemperatureUnit) -> String {
        sensors?.cpuTemperature?.formatted(in: unit) ?? "\(missing)°"
    }

    private static func power(_ sensors: SensorSample?, locale: Locale) -> String {
        sensors?.systemPower?.formatted(locale: locale) ?? "\(missing) W"
    }
}

public struct LineGlyphs: Equatable, Sendable {
    public let top: String
    public let bottom: String
}

public struct BatteryIndicator: Equatable, Sendable {
    /// Each status implies its icon, so the icon can't contradict the state.
    public enum Status: Equatable, Sendable {
        /// Drawn with a bolt.
        case charging(timeToFull: String)
        /// Drawn with the plain fill.
        case discharging(timeRemaining: String)
        /// Drawn with a plug, with "Full" above the charge.
        case charged
        /// On power but holding charge. Drawn with a plug, with pause bars above the charge.
        case paused
    }

    /// Fill level in 0...1.
    public let fraction: Double
    public let status: Status
    public let charge: String

    /// The widest expected lines, used to reserve width so the item doesn't shift.
    public static let widthTemplate = (status: "8:88", charge: "100%")

    /// An empty battery with dashes, for when no reading is available.
    static let unavailable = BatteryIndicator(
        fraction: 0,
        status: .discharging(timeRemaining: MenuBarWidgetContent.missing),
        charge: MenuBarWidgetContent.missing
    )

    init(fraction: Double, status: Status, charge: String) {
        self.fraction = fraction
        self.status = status
        self.charge = charge
    }

    init(_ sample: BatterySample, locale: Locale) {
        // Estimates are nil while macOS is still calculating.
        func clock(_ duration: Duration?) -> String {
            duration.map { $0.formatted(.time(pattern: .hourMinute).locale(locale)) } ?? "–:––"
        }
        let status: Status = switch sample.state {
        case .charging(let timeToFull): .charging(timeToFull: clock(timeToFull))
        case .discharging(let timeRemaining): .discharging(timeRemaining: clock(timeRemaining))
        case .charged: .charged
        case .notCharging: .paused
        }
        self.init(fraction: sample.charge.fraction, status: status, charge: sample.charge.formatted(locale: locale))
    }
}

public struct Readout: Equatable, Sendable {
    public let label: String
    public let value: String
    /// The widest expected value, used to reserve width so the item doesn't shift.
    public let widthTemplate: String

    init(label: String, value: String, widthTemplate: String) {
        self.label = label
        self.value = value
        self.widthTemplate = widthTemplate
    }
}

extension SystemMonitor {
    public func widgetContent(
        for module: MenuBarModule,
        style: MenuBarStyle,
        temperatureUnit: TemperatureUnit,
        locale: Locale = .autoupdatingCurrent
    ) -> MenuBarWidgetContent {
        .make(
            module: module,
            style: style,
            cpuHistory: cpuHistory,
            gpuHistory: gpuHistory,
            memory: memory,
            network: network,
            battery: battery,
            sensors: sensors,
            temperatureUnit: temperatureUnit,
            locale: locale
        )
    }
}

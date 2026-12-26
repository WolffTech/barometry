// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import BarometryKit
import Observation

/// Owns the menu bar items, keeps their widgets current, and toggles the dashboard on click.
final class StatusItemController: NSObject {
    /// Sample faster while the dashboard is open so its graphs feel live.
    private static let dashboardInterval = Duration.seconds(1)

    /// Which status items exist; they're rebuilt when this changes.
    private struct ItemLayout: Equatable {
        let layout: MenuBarLayout
        /// Part of the layout so a style change rebuilds the items, which clears their rendered
        /// content. Network content is the same in both styles but drops its label in text.
        let style: MenuBarStyle
        let modules: [MenuBarModule]
    }

    /// A status item and the modules drawn into it.
    private struct Slot {
        let item: NSStatusItem
        let style: MenuBarStyle
        let modules: [MenuBarModule]
        var renderedContent: [MenuBarWidgetContent]?
        var renderedScale: CGFloat?

        init(item: NSStatusItem, style: MenuBarStyle, modules: [MenuBarModule]) {
            self.item = item
            self.style = style
            self.modules = modules
        }
    }

    private let preferences: Preferences
    private let monitor: SystemMonitor
    private let keepAwake = KeepAwake()
    private let panel: DashboardPanel
    private var slots: [Slot] = []
    private var itemLayout: ItemLayout?

    init(preferences: Preferences, openSettings: @escaping () -> Void) {
        self.preferences = preferences
        monitor = SystemMonitor(
            interval: preferences.refreshInterval.duration,
            demand: Self.samplingDemand(for: preferences, isDashboardVisible: false)
        )
        panel = DashboardPanel(monitor: monitor, preferences: preferences, keepAwake: keepAwake, openSettings: openSettings)
        super.init()
        panel.onVisibilityChange = { [weak self] isVisible in
            self?.syncMonitor(isDashboardVisible: isVisible)
        }
        monitor.networkInterface = preferences.networkInterface.bsdName
        monitor.start()
        observe()
    }

    /// Applies preference changes and re-renders whenever the monitor publishes new readings.
    private func observe() {
        withObservationTracking {
            applyPreferences()
            renderItems()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    private func applyPreferences() {
        // Before reading `shownModules`, so a cutoff that turns Keep Awake off removes its item now.
        keepAwake.lowBatteryCutoff = preferences.keepAwakeStopsOnLowBattery ? preferences.lowBatteryCutoff : nil
        keepAwake.battery = monitor.battery
        let wanted = ItemLayout(layout: preferences.menuBarLayout, style: preferences.menuBarStyle, modules: shownModules)
        if wanted != itemLayout {
            rebuildItems(wanted)
        }
        keepAwake.cursorNudgeInterval = preferences.movesCursorWhenIdle ? preferences.cursorNudgeInterval : nil
        let interface = preferences.networkInterface.bsdName
        if monitor.networkInterface != interface {
            monitor.networkInterface = interface
        }
        syncMonitor(isDashboardVisible: panel.isVisible)
    }

    private func syncMonitor(isDashboardVisible: Bool) {
        let interval = isDashboardVisible ? Self.dashboardInterval : preferences.refreshInterval.duration
        if monitor.interval != interval {
            monitor.interval = interval
        }
        let demand = Self.samplingDemand(
            for: preferences,
            isDashboardVisible: isDashboardVisible,
            visibleDetail: panel.visibleDetail
        )
        if monitor.demand != demand {
            monitor.demand = demand
        }
    }

    private static func samplingDemand(
        for preferences: Preferences,
        isDashboardVisible: Bool,
        visibleDetail: DashboardSection? = nil
    ) -> SamplingDemand {
        SamplingDemand(
            isDashboardVisible: isDashboardVisible,
            visibleDetail: visibleDetail,
            visibleMenuBarModules: Set(preferences.menuBarModules.visible),
            hiddenDashboardSections: preferences.hiddenDashboardSections,
            monitorsLowBattery: preferences.keepAwakeStopsOnLowBattery
        )
    }

    private func rebuildItems(_ itemLayout: ItemLayout) {
        self.itemLayout = itemLayout
        let modules = itemLayout.modules
        let wanted: [(autosaveName: String, accessibilityLabel: String, modules: [MenuBarModule])] = switch itemLayout.layout {
        case .individual:
            // New status items appear to the left of existing ones, so create them in
            // reverse to get the modules in order. The autosave name keeps ⌘-drag positions.
            modules.reversed().map { ("barometry.\($0.rawValue)", $0.name, [$0]) }
        case .combined:
            [("barometry.combined", "Barometry", modules)]
        }
        // Items still wanted stay put, so Keep Awake coming and going doesn't recreate the rest.
        // Removed items keep their autosaved positions, so rebuilding doesn't undo ⌘-drags.
        var unused = Dictionary(uniqueKeysWithValues: slots.compactMap { slot in slot.item.autosaveName.map { ($0, slot.item) } })
        slots = wanted.map { wanted in
            let item = unused.removeValue(forKey: wanted.autosaveName)
                ?? makeItem(autosaveName: wanted.autosaveName, accessibilityLabel: wanted.accessibilityLabel)
            // A new slot starts without rendered content, so a style change redraws the item.
            return Slot(item: item, style: itemLayout.style, modules: wanted.modules)
        }
        for item in unused.values {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    private func makeItem(autosaveName: String, accessibilityLabel: String) -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosaveName
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(accessibilityLabel)
            button.target = self
            button.action = #selector(togglePanel(_:))
        }
        return item
    }

    /// What a module's widget shows now. Reads observable state, so a SwiftUI view that
    /// calls it updates with each reading.
    func widgetContent(for module: MenuBarModule, style: MenuBarStyle) -> MenuBarWidgetContent {
        monitor.widgetContent(for: module, style: style, temperatureUnit: preferences.temperatureUnit)
    }

    /// The modules in the menu bar now, which include Keep Awake only while it's on.
    /// Reads observable state, like `widgetContent`.
    var shownModules: [MenuBarModule] {
        preferences.menuBarModules.shown(isKeepingAwake: keepAwake.isEnabled)
    }

    /// Modules sorted by where their individual items sit in the menu bar, left to right,
    /// since ⌘-drags rather than the module order place them. Modules without an item yet
    /// keep their relative order at the end.
    func sortedByMenuBarPosition(_ modules: [MenuBarModule]) -> [MenuBarModule] {
        var positions: [MenuBarModule: CGFloat] = [:]
        for slot in slots where slot.modules.count == 1 {
            if let frame = slot.item.button?.window?.frame {
                positions[slot.modules[0]] = frame.minX
            }
        }
        return modules.enumerated()
            .sorted { (positions[$0.element] ?? .infinity, $0.offset) < (positions[$1.element] ?? .infinity, $1.offset) }
            .map(\.element)
    }

    private func renderItems() {
        for index in slots.indices {
            let modules = slots[index].modules
            let style = slots[index].style
            let scale = slots[index].item.button?.window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor
                ?? 2
            let content = modules.map { widgetContent(for: $0, style: style).quantized(forScale: scale) }
            guard content != slots[index].renderedContent || scale != slots[index].renderedScale,
                  let button = slots[index].item.button
            else { continue }

            let widgets = Array(zip(modules, content)).map { (module: $0.0, content: $0.1) }
            guard let image = MenuBarRenderer.render(style: style, widgets: widgets, scale: scale) else { continue }
            button.image = image
            slots[index].renderedContent = content
            slots[index].renderedScale = scale
        }
    }

    /// An individual module's item opens with its details pinned; the combined item opens without details.
    /// ⌥-clicking any item toggles Keep Awake instead.
    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            keepAwake.toggle()
            return
        }
        let modules = slots.first { $0.item.button === sender }?.modules ?? []
        let section = modules.count == 1 ? modules.first.map(DashboardSection.init) : nil
        panel.toggle(below: sender, showing: section)
    }
}

// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import BarometryKit
import SwiftUI

/// A classic settings window: toolbar tabs, each pane sized to its content.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let preferences: Preferences
    private let updates: UpdateController
    private let statusItems: StatusItemController
    private var window: NSWindow?
    private var lastSelectedTab = 0
    private var lastTopLeft: NSPoint?

    init(preferences: Preferences, updates: UpdateController, statusItems: StatusItemController) {
        self.preferences = preferences
        self.updates = updates
        self.statusItems = statusItems
        super.init()
    }

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        // Barometry has no Dock icon, so bring it forward or the window opens behind others.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === window else { return }
        if let tabs = closedWindow.contentViewController as? NSTabViewController,
           tabs.tabViewItems.indices.contains(tabs.selectedTabViewItemIndex) {
            lastSelectedTab = tabs.selectedTabViewItemIndex
        }
        lastTopLeft = NSPoint(x: closedWindow.frame.minX, y: closedWindow.frame.maxY)
        closedWindow.delegate = nil
        window = nil
    }

    private func makeWindow() -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        for item in [
            tab("General", symbol: "gearshape", GeneralPane(preferences: preferences)),
            tab("Menu Bar", symbol: "menubar.rectangle", MenuBarPane(preferences: preferences, statusItems: statusItems)),
            tab("Dashboard", symbol: "gauge.with.dots.needle.67percent", DashboardPane(preferences: preferences)),
            tab("Keep Awake", symbol: KeepAwake.systemImage, KeepAwakePane(preferences: preferences)),
            tab("Updates", symbol: "arrow.down.circle", UpdatesPane(updates: updates)),
        ] {
            tabs.addTabViewItem(item)
        }
        if tabs.tabViewItems.indices.contains(lastSelectedTab) {
            tabs.selectedTabViewItemIndex = lastSelectedTab
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        if let lastTopLeft {
            window.setFrameTopLeftPoint(lastTopLeft)
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
                window.center()
            }
        } else {
            window.center()
        }
        return window
    }

    private func tab(_ label: String, symbol: String, _ pane: some View) -> NSTabViewItem {
        let controller = NSHostingController(rootView: pane)
        // The window takes each pane's size as its tab is selected.
        controller.sizingOptions = .preferredContentSize
        controller.title = label
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }
}

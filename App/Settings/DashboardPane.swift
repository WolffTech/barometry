// SPDX-FileCopyrightText: 2026 Nick Wolff <nick@wolff.tech>
// SPDX-License-Identifier: GPL-3.0-only

import BarometryKit
import SwiftUI

struct DashboardPane: View {
    @Bindable var preferences: Preferences
    @State private var draggedSection: DashboardSection?

    var body: some View {
        Form {
            Section("Style") {
                ThumbnailPicker(
                    selection: $preferences.dashboardStyle,
                    options: [(.cluster, "Instrument Cluster"), (.glance, "Glance")]
                ) { style in
                    DashboardStyleThumbnail(style: style)
                }
            }
            Section {
                PowerScalePicker(scale: $preferences.powerScale)
            }
            sections
        }
        .settingsPane()
    }

    private var sections: some View {
        let order = preferences.dashboardSectionOrder
        return Section {
            ForEach(Array(order.enumerated()), id: \.element) { index, section in
                Toggle(isOn: isShown(section)) {
                    SettingsRowLabel(
                        title: section.name,
                        note: section == .power ? "Battery, temperatures, and fans" : nil,
                        icon: IconTile(section: section, size: 22),
                        isMovable: true
                    )
                }
                .toggleStyle(.switch)
                .reorderable(section, in: order, dragging: $draggedSection, move: preferences.moveDashboardSections)
                .contextMenu {
                    MoveCommands(index: index, count: order.count, move: preferences.moveDashboardSections)
                }
            }
        } header: {
            Text("Sections")
        } footer: {
            Group {
                switch preferences.dashboardStyle {
                case .cluster: Text("Drag to rearrange. Dials and rings each follow this order, with network between them.")
                case .glance: Text("Drag to rearrange.")
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private func isShown(_ section: DashboardSection) -> Binding<Bool> {
        Binding {
            !preferences.hiddenDashboardSections.contains(section)
        } set: { isShown in
            if isShown {
                preferences.hiddenDashboardSections.remove(section)
            } else {
                preferences.hiddenDashboardSections.insert(section)
            }
        }
    }
}

private struct PowerScalePicker: View {
    @Binding var scale: PowerScale
    @State private var editing = false
    @State private var customWatts = ""

    private static let presets = [25, 50, 75, 100, 150, 200, 300].compactMap(PowerScale.init(watts:))

    var body: some View {
        Picker("Power scale", selection: selection) {
            ForEach(Self.presets, id: \.self) { preset in
                Text(preset == .default ? "\(preset.watts) W (Default)" : "\(preset.watts) W").tag(preset)
            }
            if !Self.presets.contains(scale) {
                Text("\(scale.watts) W").tag(scale)
            }
            Divider()
            Text("Custom…").tag(nil as PowerScale?)
        }
        .sheet(isPresented: $editing) {
            customEditor
        }
    }

    private var selection: Binding<PowerScale?> {
        Binding {
            scale
        } set: { selected in
            if let selected {
                scale = selected
            } else {
                customWatts = String(scale.watts)
                editing = true
            }
        }
    }

    private var customEditor: some View {
        let customScale = Int(customWatts).flatMap(PowerScale.init(watts:))
        return VStack(alignment: .leading, spacing: 16) {
            Text("Custom power scale")
                .font(.headline)
            HStack {
                TextField("Maximum", text: $customWatts)
                    .textFieldStyle(.roundedBorder)
                Text("W")
            }
            HStack {
                Spacer()
                Button("Cancel") { editing = false }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    guard let customScale else { return }
                    scale = customScale
                    editing = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(customScale == nil)
            }
        }
        .padding(20)
        .frame(width: 280)
    }
}

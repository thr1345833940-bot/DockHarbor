import AppKit
import SwiftUI

// MARK: - Appearance

struct AppearancePane: View {
    @Bindable var store: SettingsStore

    private var settings: Settings { store.settings }

    var body: some View {
        Form {
            Section {
                DesignPresetPicker(settings: $store.settings)
            } header: {
                HStack {
                    Text("Design")
                    FooterText(designNote).helpOnly()
                }
            }

            Section {
                Picker("Position", selection: $store.settings.edge) {
                    ForEach(BarEdge.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Bar Height", selection: $store.settings.barSize) {
                    ForEach(BarSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                LabeledContent("Thickness") {
                    HStack {
                        Slider(value: $store.settings.thicknessNudge, in: -6...12, step: 1)
                        Text(nudgeLabel).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 74, alignment: .trailing)
                    }
                }
                Picker("Bar Width", selection: $store.settings.spanMode) {
                    ForEach(SpanMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Button Style", selection: $store.settings.itemStyle) {
                    ForEach(BarItemStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(settings.edge.isVertical)
                .help(
                    settings.edge.isVertical
                        ? "A left or right bar has no room for labels."
                        : "Whether each item is an icon or an icon with its name.")

                if settings.itemStyle == .expanded && !settings.edge.isVertical {
                    LabeledContent(
                        settings.spanMode == .fullSpan
                            ? String(localized: "Button width") : String(localized: "Widest button")
                    ) {
                        HStack {
                            Slider(value: $store.settings.expandedItemWidth, in: 72...320, step: 4)
                            Text(verbatim: "\(Int(settings.expandedItemWidth)) pt").monospacedDigit()
                        }
                    }
                }

                LabeledContent(settings.edge.isVertical ? "Columns" : "Rows") {
                    Stepper(value: $store.settings.barRows, in: 1...BarLayout.maximumRows) {
                        Text(rowsLabel).monospacedDigit()
                    }
                }

                Picker("Alignment", selection: $store.settings.itemAlignment) {
                    ForEach(ItemAlignment.allCases, id: \.self) {
                        Text($0.title(for: settings.edge)).tag($0)
                    }
                }
                .disabled(settings.spanMode != .fullSpan)
                .help(
                    settings.spanMode == .fullSpan
                        ? "Where the items sit along the bar."
                        : "A bar that hugs its icons has no spare room to align them in.")
            } header: {
                HStack {
                    Text("Layout")
                    FooterText(
                        settings.itemStyle == .expanded && settings.edge.isVertical
                            ? verticalLabelNote : nil
                    ).helpOnly()
                }
            }

            Section {
                Picker("Material", selection: $store.settings.material) {
                    ForEach(BarMaterial.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Appearance", selection: $store.settings.appearance) {
                    ForEach(BarAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if settings.material == .custom {
                    ColorPicker(
                        "Colour",
                        selection: Binding(
                            get: { Color(nsColor: settings.tint.color).opacity(1) },
                            set: { colour in
                                store.settings.tint = BarTint(
                                    color: NSColor(colour), opacity: store.settings.tint.opacity)
                            }
                        ), supportsOpacity: false)
                    LabeledContent("Opacity") {
                        HStack {
                            Slider(value: $store.settings.tint.opacity, in: 0.15...1, step: 0.05)
                            Text(verbatim: "\(Int((settings.tint.opacity * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Material")
                    FooterText(settings.material == .custom ? customMaterialNote : nil).helpOnly()
                }
            }

            Section {
                LabeledContent("Icon padding") {
                    Stepper(value: $store.settings.iconPadding, in: 0...8, step: 1) {
                        Text(verbatim: "\(Int(settings.iconPadding)) pt").monospacedDigit()
                    }
                }
                LabeledContent("Icon spacing") {
                    Stepper(value: $store.settings.itemSpacing, in: 0...16, step: 1) {
                        Text(verbatim: "\(Int(settings.itemSpacing)) pt").monospacedDigit()
                    }
                }
                LabeledContent("Corner radius") {
                    Stepper(value: $store.settings.cornerRadius, in: 0...16, step: 1) {
                        Text(verbatim: "\(Int(settings.cornerRadius)) pt").monospacedDigit()
                    }
                }
                .disabled(settings.spanMode == .fullSpan)
                .help(
                    settings.spanMode == .fullSpan
                        ? "A bar that spans the screen edge squares off its corners."
                        : "How rounded the bar's corners are.")
            } header: {
                HStack {
                    Text("Metrics")
                    FooterText(appearanceNote).helpOnly()
                }
            }
        }
        .formStyle(.grouped)
    }

    private let designNote = String(
        localized: """
            One click sets the position, size, span, item style and alignment below, and turns the Trash \
            and the Apps Menu on. Everything else is left as you had it. Change any of those settings \
            afterwards and the bar becomes your Custom design, kept under the last tile — so you can \
            try one of the other three and click Custom to come straight back to it.
            """,
        comment: "Footer under the design tiles")

    private let verticalLabelNote = String(
        localized: """
            A left or right bar is only one icon wide, so there is no room for labels. Items stay \
            icons until you move the bar to the bottom.
            """,
        comment: "Footer: why labels are refused on a left or right bar")

    private let customMaterialNote = String(
        localized: """
            A flat colour instead of a blur. Appearance still decides whether the labels and icons are \
            drawn light or dark, so set it to match what you picked.
            """,
        comment: "Footer under the custom colour controls")

    private let appearanceNote = String(
        localized: """
            Small is 32 points thick; Big is half again as thick, for larger targets. Extra rows \
            stack that thickness again for each one, and the items spread across them — on a \
            left or right bar they are columns instead. A full-width bar squares off its \
            corners. With labels on, every running app becomes a button of the width above — exactly \
            that width when the bar spans the edge, at most that width when it hugs its icons. They \
            shrink together when the bar fills up, and fall back to plain icons when there is no room \
            left for text.
            """,
        comment: "Footer under the layout controls")

    private var rowsLabel: String {
        let rows = settings.rowCount
        // Two plurals rather than a count in front of a noun: a language that inflects the noun
        // with the number cannot be served by pasting an "s" on the end of either word.
        // Pluralised in Localizable.stringsdict.
        return settings.edge.isVertical
            ? String(localized: "\(rows) columns", comment: "How many columns a vertical bar has")
            : String(localized: "\(rows) rows", comment: "How many rows a horizontal bar has")
    }

    private var nudgeLabel: String {
        let nudge = Int(settings.thicknessNudge)
        guard nudge != 0 else {
            return String(
                localized: "default",
                comment: "Thickness slider at zero: the bar is its size's own thickness, Small or Big")
        }
        // "pt" is the typographic point, which is the abbreviation in every locale macOS ships.
        return nudge > 0 ? "+\(nudge) pt" : "\(nudge) pt"
    }
}


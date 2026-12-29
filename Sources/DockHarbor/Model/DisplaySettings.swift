import CoreGraphics
import Foundation

/// Per-display overrides applied on top of global `Settings`.
///
/// Any `nil` field inherits the global setting. Works uniformly for both physical displays
/// (keyed by hardware display UUID) and Splits virtual displays (keyed by stable virtual screen
/// identity so divider/HiDPI tweaks preserve the user's arrangement).
struct DisplayOverride: Codable, Equatable, Sendable {
    /// Cached human-readable name so disconnected displays remain identifiable in Settings.
    var displayName: String?
    /// `nil` inherits `Settings.screenMode`; `true` forces a bar on this display; `false` hides it.
    var showBar: Bool?
    var edge: BarEdge?
    var spanMode: SpanMode?
    var barSize: BarSize?
    var itemStyle: BarItemStyle?
    var autohide: Bool?
    /// `nil` inherits `Settings.screenMode == .perDisplay`; `true` filters to this display's
    /// windows; `false` shows all windows.
    var onlyOwnWindows: Bool?

    var isEmpty: Bool {
        showBar == nil && edge == nil && spanMode == nil && barSize == nil
            && itemStyle == nil && autohide == nil && onlyOwnWindows == nil
    }

    init(
        displayName: String? = nil,
        showBar: Bool? = nil,
        edge: BarEdge? = nil,
        spanMode: SpanMode? = nil,
        barSize: BarSize? = nil,
        itemStyle: BarItemStyle? = nil,
        autohide: Bool? = nil,
        onlyOwnWindows: Bool? = nil
    ) {
        self.displayName = displayName
        self.showBar = showBar
        self.edge = edge
        self.spanMode = spanMode
        self.barSize = barSize
        self.itemStyle = itemStyle
        self.autohide = autohide
        self.onlyOwnWindows = onlyOwnWindows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        displayName = try? c.decodeIfPresent(String.self, forKey: .displayName)
        showBar = try? c.decodeIfPresent(Bool.self, forKey: .showBar)
        edge = try? c.decodeIfPresent(BarEdge.self, forKey: .edge)
        spanMode = try? c.decodeIfPresent(SpanMode.self, forKey: .spanMode)
        barSize = try? c.decodeIfPresent(BarSize.self, forKey: .barSize)
        itemStyle = try? c.decodeIfPresent(BarItemStyle.self, forKey: .itemStyle)
        autohide = try? c.decodeIfPresent(Bool.self, forKey: .autohide)
        onlyOwnWindows = try? c.decodeIfPresent(Bool.self, forKey: .onlyOwnWindows)
    }
}

/// Snapshot of a connected display (physical or Splits virtual) for per-display identity and UI.
struct ConnectedDisplay: Equatable, Identifiable, Sendable {
    /// Splits assigns this vendor ID to every `CGVirtualDisplay` it creates.
    static let splitsVendorID: UInt32 = 0xEEEE

    var id: String { key }
    var displayID: CGDirectDisplayID
    var key: String
    var name: String
    var width: Int
    var height: Int
    var isVirtual: Bool
    var isMenuBar: Bool

    var summaryLabel: String {
        let dims = "\(width)×\(height)"
        if isVirtual {
            let tag = String(localized: "Virtual", comment: "Tag for a Splits virtual display in Settings")
            return "\(name) (\(dims) · \(tag))"
        }
        return "\(name) (\(dims))"
    }
}

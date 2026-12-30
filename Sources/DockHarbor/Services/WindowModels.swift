import AppKit
import ApplicationServices

struct AppWindow {
    let element: AXUIElement
    let title: String
    /// `AXStandardWindow`, `AXDialog`, `AXSystemDialog`, `AXFloatingWindow`… or empty when the app
    /// does not say. This is what separates a real window from the toolbars and panels that share
    /// the same attribute.
    let subrole: String
    let isMinimized: Bool
    let isFullScreen: Bool
    /// The element is this window's item in the app's Window menu rather than the window itself.
    ///
    /// Accessibility will not enumerate a window on another Space, but the app's own Window menu
    /// lists it — and pressing that item, with the app frontmost, is a route to the window that
    /// needs no element obtained in advance. Measured: pressing it *before* activating does not
    /// cross the Space; activating first does.
    var isMenuProxy: Bool = false
    /// This window is not on the Space we are looking at.
    ///
    /// `AXWindows` lists the active Space and nothing else, so an entry that had to be recovered
    /// some other way — the focused/main attributes, or the element cache — is by construction one
    /// that `AXWindows` declined to return, which is to say one on another Space.
    var isOffSpace: Bool = false
    /// The display this window's origin sits on, when anyone asked. Only `ScreenMode.perDisplay`
    /// does, and only on a machine with more than one display — see `WindowInfoService`.
    var display: CGDirectDisplayID?

    /// A modal the app has put up. Combined with "and the app is not frontmost", this is the one
    /// attention signal macOS actually lets another process see.
    var isDialog: Bool {
        subrole == "AXDialog" || subrole == "AXSystemDialog"
    }

    /// Evidence that the display this window is on is *currently* showing a full-screen Space.
    ///
    /// A full-screen window on some other Space is emphatically not that, and treating it as such
    /// makes the bar behave, on an ordinary desktop, as though it were in full screen.
    var showsActiveSpaceFullScreen: Bool { isFullScreen && !isOffSpace }

    /// Whether this deserves a button and a place in the window list.
    ///
    /// Windowless AX entries — toolbars, palettes, the ghost windows some apps keep around — arrive
    /// in the same array and would otherwise become buttons for nothing. A title used to be the only
    /// filter, but a full-screen window frequently reports none, which is how full-screen windows
    /// went missing from the bar; a standard subrole vouches for those.
    var isListable: Bool {
        !title.isEmpty || subrole == (kAXStandardWindowSubrole as String)
    }
}

/// A window reduced to what fixes its place in the cycle: what the bar calls it, and where it is.
struct CycleKey: Equatable {
    var title: String
    /// The window's screen origin, or zero for one that will not say — a menu-listed window on
    /// another Space, mostly, which has no geometry to report.
    var origin: CGPoint
}

/// A window as the bar models it — no `AXUIElement`, so it can be compared, stored and diffed.
///
/// A session token maps back to a validated AX element; a window server number enhances matching.
struct WindowRef: Equatable {
    var pid: pid_t
    var title: String
    var isMinimized: Bool
    /// In a native full-screen space of its own.
    var isFullScreen: Bool = false
    /// Not on the Space we are looking at, so Accessibility would not enumerate it.
    var isOffSpace: Bool = false
    /// False for a window we know exists but cannot address: Accessibility only exposes the active
    /// Space, so a full-screen window elsewhere has no element to raise. Clicking one activates its
    /// app instead, which is the same thing the system Dock's own icon can offer.
    var isReachable: Bool = true
    /// The app's focused window. Without this every window of the active app would draw as active.
    var isFocused: Bool = false
    /// Distinguishes two windows of one app that happen to share a title.
    var duplicateIndex: Int = 0
    var stableID: UInt64?
    var windowNumber: CGWindowID?
    var displayOrdinal: Int?
    var frame: CGRect?
    var displayTitle: String {
        guard let displayOrdinal else { return title }
        return "\(title) (\(displayOrdinal))"
    }
    /// Which display the window is on, or `nil` when nobody asked — which is every mode but
    /// `ScreenMode.perDisplay`. A window with no display is shown on every bar rather than none.
    var display: CGDirectDisplayID?

    var id: String {
        if let stableID { return "window:\(pid):session:\(stableID)" }
        return "window:\(pid):\(title)#\(duplicateIndex)"
    }
}

/// Wraps `[AXUIElement]` across actor hops strictly for handing scanned windows back to
/// `WindowObserver` on the main actor.
struct UncheckedAXElements: @unchecked Sendable {
    let elements: [AXUIElement]
}

/// Pure-value result of scanning one process's windows off the main thread.
struct ProcessWindowScan: Sendable {
    var refs: [WindowRef]
    var hasDialog: Bool
    var fullScreenDisplays: Set<CGDirectDisplayID>
    var timedOut: Bool
    var elapsed: TimeInterval
    var observedElements: UncheckedAXElements
}

/// Per-application window lists, via the Accessibility API.
///
/// Entirely optional: everything else in DockHarbor works without any permission, and this degrades to
/// a single "grant access" menu item when Accessibility has not been granted.

import AppKit
import ApplicationServices

extension WindowService {
    /// Positive observations can be used even if an app runs out of the total AX budget.
    /// Only a complete scan may replace earlier observations for that process.
    nonisolated static func queryFullScreenDisplays(
        pid: pid_t, displayBounds: [(CGDirectDisplayID, CGRect)]
    ) -> FullScreenObservation {
        guard AXIsProcessTrusted() else { return FullScreenObservation() }
        let deadline = ProcessInfo.processInfo.systemUptime + Double(fullScreenQueryTimeout)
        func remaining() -> Float? {
            let seconds = deadline - ProcessInfo.processInfo.systemUptime
            return seconds > 0.001 ? Float(seconds) : nil
        }
        let application = AXUIElementCreateApplication(pid)
        guard let timeout = remaining() else { return FullScreenObservation() }
        AXUIElementSetMessagingTimeout(application, timeout)
        var listed: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &listed) == .success,
              let windows = listed as? [AXUIElement] else { return FullScreenObservation() }

        var result = FullScreenObservation(complete: true)
        var sawStandardWindow = false
        // AXWindows is the current Space list. Checking it once also handles transient focus
        // on popovers or IME windows, without treating a non-full-screen popover as a negative.
        for window in windows {
            guard let timeout = remaining() else {
                result.complete = false
                break
            }
            AXUIElementSetMessagingTimeout(window, timeout)
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value)
            if status == .attributeUnsupported || status == .noValue { continue }
            guard status == .success, let flag = value as? NSNumber else {
                result.complete = false
                continue
            }
            guard flag.boolValue else {
                if !sawStandardWindow, let timeout = remaining() {
                    AXUIElementSetMessagingTimeout(window, timeout)
                    var subrole: CFTypeRef?
                    if AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole) == .success,
                       subrole as? String == kAXStandardWindowSubrole as String {
                        sawStandardWindow = true
                    }
                }
                continue
            }
            guard let timeout = remaining(),
                  let origin = axPoint(of: window, kAXPositionAttribute, timeout: timeout) else {
                result.complete = false
                continue
            }
            if let display = displayBounds.first(where: { $0.1.contains(origin) })?.0 {
                result.displays.insert(display)
            } else if let timeout = remaining(),
                      let size = axSize(of: window, kAXSizeAttribute, timeout: timeout),
                      let owner = WindowClearance.owningDisplay(
                        for: CGRect(origin: origin, size: size), screens: displayBounds.map(\.1)) {
                result.displays.insert(displayBounds[owner].0)
            } else {
                result.complete = false
            }
        }
        // During Space transitions AXWindows can contain only auxiliary windows or be empty.
        // Such a sample can add observations but cannot refute the sweep's full-screen state.
        result.complete = result.complete && (sawStandardWindow || !result.displays.isEmpty)
        return result
    }

    /// Thread-safe off-main-actor per-process scan used by `WindowInfoService` so periodic 5s sweeps
    /// and AX notifications never block `@MainActor`.
    nonisolated func scanProcessOffMain(
        pid: pid_t,
        fallbackTitle: String,
        includeFocus: Bool,
        includingOffSpace: Bool,
        includingDisplays: Bool,
        tracksDialogs: Bool,
        displayBounds: [(CGDirectDisplayID, CGRect)]
    ) -> ProcessWindowScan {
        let started = ProcessInfo.processInfo.systemUptime
        guard AXIsProcessTrusted() else {
            return ProcessWindowScan(
                refs: [], hasDialog: false, fullScreenDisplays: [],
                timedOut: false, elapsed: 0, observedElements: UncheckedAXElements(elements: []))
        }

        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, WindowService.messagingTimeout)

        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        let timedOut = status == .cannotComplete
        sharedState.lock.lock()
        sharedState.didTimeOut[pid] = timedOut
        sharedState.lock.unlock()

        guard status == .success, let elements = value as? [AXUIElement] else {
            return ProcessWindowScan(
                refs: [], hasDialog: false, fullScreenDisplays: [],
                timedOut: timedOut,
                elapsed: ProcessInfo.processInfo.systemUptime - started,
                observedElements: UncheckedAXElements(elements: []))
        }

        var offSpace: [AXUIElement] = []
        if includingOffSpace {
            for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                var found: CFTypeRef?
                guard AXUIElementCopyAttributeValue(
                    application, attribute as CFString, &found) == .success,
                    let found
                else { continue }
                let window = found as! AXUIElement
                guard !elements.contains(where: { CFEqual($0, window) }),
                      !offSpace.contains(where: { CFEqual($0, window) })
                else { continue }
                offSpace.append(window)
            }
        }

        var windows = elements.map {
            Self.axDescribe($0, isOffSpace: false, wantsDisplay: includingDisplays, displayBounds: displayBounds)
        }
        if includingOffSpace {
            windows += offSpace.map {
                Self.axDescribe($0, isOffSpace: true, wantsDisplay: includingDisplays, displayBounds: displayBounds)
            }
            rememberOffMain(windows, for: pid)
            windows += recoveredFullScreenOffMain(
                for: pid, excluding: windows, wantsDisplay: includingDisplays, displayBounds: displayBounds)
            windows += Self.axMenuListedWindows(application: application, known: windows)
        } else {
            rememberOffMain(windows, for: pid)
        }

        let focused = includeFocus ? Self.axElement(application, kAXFocusedWindowAttribute) : nil
        let refs = makeRefs(pid: pid, windows: windows, fallbackTitle: fallbackTitle, focused: focused)

        let hasDialog = tracksDialogs && windows.contains(where: \.isDialog)
        var fsDisplays: Set<CGDirectDisplayID> = []
        for window in windows where window.showsActiveSpaceFullScreen {
            if let existing = window.display {
                fsDisplays.insert(existing)
            } else if let origin = Self.axPoint(of: window.element, kAXPositionAttribute),
                      let display = displayBounds.first(where: { $0.1.contains(origin) })?.0 {
                fsDisplays.insert(display)
            }
        }

        return ProcessWindowScan(
            refs: refs,
            hasDialog: hasDialog,
            fullScreenDisplays: fsDisplays,
            timedOut: false,
            elapsed: ProcessInfo.processInfo.systemUptime - started,
            observedElements: UncheckedAXElements(elements: windows.map(\.element)))
    }

    nonisolated private func rememberOffMain(_ windows: [AppWindow], for pid: pid_t) {
        let seen = windows.filter(\.isFullScreen).map(\.element)
        guard !seen.isEmpty else { return }
        sharedState.lock.lock()
        var known = sharedState.fullScreenCache[pid] ?? []
        for element in seen where !known.contains(where: { CFEqual($0, element) }) {
            known.append(element)
        }
        sharedState.fullScreenCache[pid] = known
        sharedState.lock.unlock()
    }

    nonisolated private func recoveredFullScreenOffMain(
        for pid: pid_t,
        excluding current: [AppWindow],
        wantsDisplay: Bool,
        displayBounds: [(CGDirectDisplayID, CGRect)]
    ) -> [AppWindow] {
        sharedState.lock.lock()
        let cached = sharedState.fullScreenCache[pid] ?? []
        sharedState.lock.unlock()
        guard !cached.isEmpty else { return [] }

        var alive: [AXUIElement] = []
        var recovered: [AppWindow] = []
        for element in cached {
            guard let title = Self.axString(of: element, kAXTitleAttribute) else { continue }
            alive.append(element)
            guard !current.contains(where: { CFEqual($0.element, element) }) else { continue }
            let disp: CGDirectDisplayID? = wantsDisplay
                ? Self.axPoint(of: element, kAXPositionAttribute)
                    .flatMap { origin in displayBounds.first(where: { $0.1.contains(origin) })?.0 }
                : nil
            recovered.append(AppWindow(
                element: element,
                title: title,
                subrole: Self.axString(of: element, kAXSubroleAttribute) ?? (kAXStandardWindowSubrole as String),
                isMinimized: false,
                isFullScreen: true,
                isOffSpace: true,
                display: disp))
        }
        sharedState.lock.lock()
        sharedState.fullScreenCache[pid] = alive.isEmpty ? nil : alive
        sharedState.lock.unlock()
        return recovered
    }

    nonisolated private static func axDescribe(
        _ element: AXUIElement,
        isOffSpace: Bool,
        wantsDisplay: Bool,
        displayBounds: [(CGDirectDisplayID, CGRect)]
    ) -> AppWindow {
        let disp: CGDirectDisplayID? = wantsDisplay
            ? axPoint(of: element, kAXPositionAttribute)
                .flatMap { origin in displayBounds.first(where: { $0.1.contains(origin) })?.0 }
            : nil
        return AppWindow(
            element: element,
            title: axString(of: element, kAXTitleAttribute) ?? "",
            subrole: axString(of: element, kAXSubroleAttribute) ?? "",
            isMinimized: axBool(of: element, kAXMinimizedAttribute) ?? false,
            isFullScreen: axBool(of: element, "AXFullScreen") ?? false,
            isOffSpace: isOffSpace,
            display: disp)
    }

    nonisolated func makeRefs(
        pid: pid_t, windows: [AppWindow], fallbackTitle: String, focused: AXUIElement?
    ) -> [WindowRef] {
        typealias Candidate = WindowIdentityTable<AXUIElement>.Candidate
        let list = windows.filter(\.isListable)
        let candidates = list.map { window in
            Candidate(element: window.element,
                number: window.isMenuProxy ? nil : Self.windowNumber(window.element),
                title: window.title.isEmpty ? fallbackTitle : window.title,
                isMenuProxy: window.isMenuProxy)
        }
        let prior = sharedState.lock.withLock { sharedState.identities.snapshot(pid: pid) }
        let rebindable = Set(prior.filter { record in
            guard let number = record.candidate.number,
                  candidates.contains(where: { $0.number == number && !CFEqual($0.element, record.candidate.element) })
            else { return false }
            return Self.axString(of: record.candidate.element, kAXRoleAttribute) == (kAXWindowRole as String)
                && Self.windowNumber(record.candidate.element) == number
        }.map(\.id))
        let liveMissing = Set(prior.filter { record in
            guard !record.candidate.isMenuProxy,
                  !candidates.contains(where: {
                      WindowIdentityTable<AXUIElement>.matches(record.candidate, $0, equal: CFEqual)
                  }) else { return false }
            // AXWindows can omit a live window on another Space. Keep its identity dormant only
            // if the old AX element still answers as a window; a closed element cannot be used.
            return Self.axString(of: record.candidate.element, kAXRoleAttribute) == (kAXWindowRole as String)
        }.map(\.id))
        let records = sharedState.lock.withLock {
            sharedState.identities.update(pid: pid, candidates: candidates, equal: CFEqual,
                                         canRebind: { rebindable.contains($0.id) },
                                         retainMissing: { liveMissing.contains($0.id) })
        }
        let focusedNumber = focused.flatMap(Self.windowNumber)
        return records.compactMap { record in
            let matching = candidates.indices.filter {
                WindowIdentityTable<AXUIElement>.matches(record.candidate, candidates[$0], equal: CFEqual)
            }
            guard matching.count == 1, let index = matching.first else { return nil }
            let window = list[index]
            let number = record.candidate.number
            // When the server number is unavailable, geometry is only a preview hint. It never
            // decides which window is clicked or closed.
            var frame: CGRect?
            if number == nil, !window.isMenuProxy,
               let origin = Self.axPoint(of: window.element, kAXPositionAttribute) {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(window.element, kAXSizeAttribute as CFString, &value) == .success,
                   let value, CFGetTypeID(value) == AXValueGetTypeID() {
                    var size = CGSize.zero
                    if AXValueGetValue(value as! AXValue, .cgSize, &size) { frame = CGRect(origin: origin, size: size) }
                }
            }
            let ambiguousProxy = window.isMenuProxy && candidates.filter { $0.title == record.candidate.title }.count > 1
            return WindowRef(pid: pid, title: record.candidate.title, isMinimized: window.isMinimized,
                isFullScreen: window.isFullScreen, isOffSpace: window.isOffSpace,
                isReachable: !ambiguousProxy, isFocused: focused.map { CFEqual($0, window.element) } == true
                    || (focusedNumber != nil && focusedNumber == number),
                stableID: record.id, windowNumber: number,
                displayOrdinal: record.needsNumber ? record.ordinal : nil, frame: frame,
                display: window.display)
        }
    }

    nonisolated private static func axMenuListedWindows(
        application: AXUIElement, known: [AppWindow]
    ) -> [AppWindow] {
        let knownTitles = Set(known.map(\.title).filter { !$0.isEmpty })
        guard !knownTitles.isEmpty, let bar = axElement(application, kAXMenuBarAttribute) else { return [] }
        for menu in (axChildren(bar) ?? []).reversed() {
            guard let contents = axChildren(menu)?.first, let items = axChildren(contents) else { continue }
            let titled = items.map { ($0, axString(of: $0, kAXTitleAttribute) ?? "") }
            guard let separator = titled.lastIndex(where: { $0.1.isEmpty }) else { continue }
            let group = titled[(separator + 1)...]
            guard group.contains(where: { knownTitles.contains($0.1) }) else { continue }
            return group
                .filter { !$0.1.isEmpty && !knownTitles.contains($0.1) }
                .map { item, title in
                    AppWindow(
                        element: item,
                        title: title,
                        subrole: kAXStandardWindowSubrole as String,
                        isMinimized: false,
                        isFullScreen: false,
                        isMenuProxy: true,
                        isOffSpace: true)
                }
        }
        return []
    }

    nonisolated private static func axElement(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(parent, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value
        else { return nil }
        let child = value as! AXUIElement
        AXUIElementSetMessagingTimeout(child, WindowService.messagingTimeout)
        return child
    }

    nonisolated private static func axChildren(_ parent: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(parent, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            parent, kAXChildrenAttribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    nonisolated static func axString(of element: AXUIElement, _ attribute: String) -> String? {
        AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    nonisolated static func axBool(
        of element: AXUIElement, _ attribute: String, timeout: Float = WindowService.messagingTimeout
    ) -> Bool? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value
        else { return nil }
        if CFGetTypeID(value) == CFBooleanGetTypeID() { return CFBooleanGetValue((value as! CFBoolean)) }
        return (value as? NSNumber)?.boolValue
    }

    nonisolated private static func axPoint(
        of element: AXUIElement, _ attribute: String, timeout: Float = WindowService.messagingTimeout
    ) -> CGPoint? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue as! AXValue, .cgPoint, &point) else { return nil }
        return point
    }

    nonisolated private static func axSize(
        of element: AXUIElement, _ attribute: String, timeout: Float = WindowService.messagingTimeout
    ) -> CGSize? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let axValue = value, CFGetTypeID(axValue) == AXValueGetTypeID()
        else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

}

import AppKit

extension BarContentView {
    // MARK: - Hit testing

    func itemView(at point: NSPoint) -> ItemView? {
        itemViews.first { $0.frame.contains(point) }
    }

    /// Keeps the background clickable.
    ///
    /// The pin tray and the vibrancy layer are both sized to the whole bar, so left to itself
    /// `hitTest` hands a click on the empty run to one of them rather than to us. They are
    /// decoration and answer no events; only the cells are real targets, and they sit above both.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let current = view, current !== self {
            if current is ItemView { return hit }
            view = current.superview
        }
        return view === self ? self : hit
    }

    /// The bar's own menu, for the empty run a full-width bar leaves beside its cells.
    ///
    /// Cells answer for themselves — `ItemView` consumes its own right-click — so anything arriving
    /// here landed on the background, and the menu is about the bar rather than about a task.
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let menu = delegate?.barContent(self, menuForBackgroundAt: insertionIndex(at: point))
        else { return }

        beginInteraction()
        defer { endInteraction() }
        // Anchored to the bar's inward edge the way a cell's menu is, so it opens over the screen
        // rather than off it.
        let location: NSPoint = switch settings.edge {
        case .bottom: NSPoint(x: point.x, y: bounds.maxY + 4)
        case .left: NSPoint(x: bounds.maxX + 4, y: point.y)
        case .right: NSPoint(x: -4, y: point.y)
        }
        menu.popUp(positioning: nil, at: location, in: self)
    }

    /// Insertion index for a drop, measured along the bar's long axis within the row it landed in.
    func insertionIndex(at point: NSPoint) -> Int {
        let row = rowIndex(at: point)
        guard let range = rowRanges.indices.contains(row) ? rowRanges[row] : rowRanges.last
        else { return items.count }

        let position = settings.edge.isVertical ? bounds.height - point.y : point.x
        // Walk the real origins: in full-width mode there is a gap before the trailing group, and a
        // drop into that gap means "at the end of the main run", not "past the Trash".
        for index in range where position < cellOrigins[index] + cellLengths[index] / 2 {
            return index
        }
        return range.upperBound
    }

    /// Which row a point is over, measured the same way `rowBand` places them.
    private func rowIndex(at point: NSPoint) -> Int {
        guard metrics.rows > 1, !rowRanges.isEmpty else { return 0 }
        let across = settings.edge.isVertical ? point.x : bounds.height - point.y
        let thickness = (settings.edge.isVertical ? bounds.width : bounds.height) / CGFloat(metrics.rows)
        guard thickness > 0 else { return 0 }
        return min(rowRanges.count - 1, max(0, Int(across / thickness)))
    }

    // MARK: - Keyboard

    /// Puts the keyboard on the bar, on the cell of the app in front.
    ///
    /// Called before DockHarbor activates, while the cells still say which app is in front: activating
    /// is what stops them saying it, since from then on the app in front is DockHarbor.
    func beginKeyboardNavigation() {
        guard keyboardFocus == nil, let start = BarNavigation.entry(in: items) else { return }
        typed = ""
        setKeyboardFocus(start, announce: true)
    }

    func endKeyboardNavigation() {
        guard keyboardFocus != nil else { return }
        keyboardFocus = nil
        typed = ""
        for view in itemViews { view.hasKeyboardFocus = false }
        // The clock's calendar too, which arriving on it by keyboard brings up just as hovering does.
        hideTooltip()
        if window?.firstResponder is ItemView { window?.makeFirstResponder(nil) }
    }

    /// - Parameter announce: whether this is a move the user should hear about. A rebuild that
    ///   leaves the keyboard where it was is not, and saying so would repeat the cell every time.
    func setKeyboardFocus(_ index: Int, announce: Bool) {
        guard itemViews.indices.contains(index) else { return }
        keyboardFocus = index
        for (position, view) in itemViews.enumerated() { view.hasKeyboardFocus = position == index }
        let view = itemViews[index]
        if window?.firstResponder !== view { window?.makeFirstResponder(view) }
        guard announce else { return }
        NSAccessibility.post(element: view, notification: .focusedUIElementChanged)
        // The name, for anyone who can see the bar but not tell its icons apart: the same label the
        // pointer would have brought up.
        showLabel(for: view)
    }

    /// Keys arrive at the focused cell and come up the responder chain to here. Anything this does
    /// not recognise goes on up, to the window, which beeps.
    override func keyDown(with event: NSEvent) {
        guard let current = keyboardFocus, itemViews.indices.contains(current) else {
            super.keyDown(with: event)
            return
        }
        let isTyping = !typed.isEmpty && Date().timeIntervalSince(typedAt) < Self.typingTimeout
        guard let command = BarKeyCommand.resolve(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            characters: event.characters,
            edge: settings.edge,
            isTyping: isTyping)
        else {
            super.keyDown(with: event)
            return
        }
        perform(command, from: current, isTyping: isTyping)
    }

    private func perform(_ command: BarKeyCommand, from current: Int, isTyping: Bool) {
        if case .type(let characters) = command {
            typeSelect(characters, from: current, continuing: isTyping)
            return
        }
        typed = ""
        let view = itemViews[current]

        switch command {
        case .previous, .next, .first, .last:
            // Nowhere to go at the ends is not an error, and a beep for it would be one.
            guard let target = BarNavigation.target(of: command, from: current, in: items) else { return }
            setKeyboardFocus(target, announce: true)

        case .press(let modifiers):
            // A click, with the same reading of the modifiers a click gets — so a key that means
            // nothing on this cell does nothing, as the click would, except say so.
            guard let action = ClickAction.resolve(modifiers: modifiers, for: view.item) else {
                NSSound.beep()
                return
            }
            itemView(view, clicked: action)

        case .showMenu:
            view.showMenu()

        case .leave:
            onLeaveKeyboard?()

        case .type:
            break
        }
    }

    /// Jumps to the cell whose name starts with what has been typed. Matched against the name
    /// VoiceOver reads, which is the translated one: the Trash is found by what it is called in the
    /// language in use.
    private func typeSelect(_ characters: String, from current: Int, continuing: Bool) {
        typed = continuing ? typed + characters : characters
        typedAt = Date()
        let labels = items.map { CellDescription(item: $0)?.label }
        guard let target = BarNavigation.match(typed, labels: labels, from: current) else {
            NSSound.beep()
            return
        }
        if target != current { setKeyboardFocus(target, announce: true) }
    }

    // MARK: - Accessibility

    /// A list, as the system Dock's own is, so VoiceOver can say how long the bar is and where along
    /// it a cell stands.
    override func isAccessibilityElement() -> Bool { true }

    override func accessibilityRole() -> NSAccessibility.Role? { .list }

    override func accessibilityLabel() -> String? { "DockHarbor" }

    override func accessibilityOrientation() -> NSAccessibilityOrientation {
        settings.edge.isVertical ? .vertical : .horizontal
    }

    /// The cells, in bar order. Left to itself AppKit lists subviews in the order they were added,
    /// and a cell made for an app that launched mid-session is added last wherever it sits — so
    /// VoiceOver would have read the bar in the order its apps were opened.
    override func accessibilityChildren() -> [Any]? {
        itemViews.filter { $0.isAccessibilityElement() }
    }

}

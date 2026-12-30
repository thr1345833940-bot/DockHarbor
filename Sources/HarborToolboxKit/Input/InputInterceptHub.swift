import AppKit
import ApplicationServices
import os

@MainActor
final class InputInterceptHub {
    struct Options: Equatable, Sendable {
        var keyboardUntil: TimeInterval?
        var reverseVertical = false
        var reverseHorizontal = false
        var mask: CGEventMask {
            var mask: CGEventMask = 0
            if keyboardUntil != nil {
                for type: CGEventType in [.keyDown, .keyUp, .flagsChanged] { mask |= 1 << type.rawValue }
            }
            if reverseVertical { mask |= 1 << CGEventType.scrollWheel.rawValue }
            return mask
        }
    }

    private final class Session: @unchecked Sendable {
        struct LoopBox: @unchecked Sendable { let loop: CFRunLoop }
        struct State: Sendable {
            var options: Options
            var stopped = false
            var loop: LoopBox?
        }
        let state: OSAllocatedUnfairLock<State>
        let failed: @Sendable () -> Void
        let expired: @Sendable () -> Void
        var port: CFMachPort?
        init(options: Options, failed: @escaping @Sendable () -> Void, expired: @escaping @Sendable () -> Void) {
            state = OSAllocatedUnfairLock(initialState: State(options: options))
            self.failed = failed
            self.expired = expired
        }

        func start() -> Bool {
            let mask = state.withLock { $0.options.mask }
            guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    return Unmanaged<Session>.fromOpaque(context).takeUnretainedValue().handle(type, event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
            self.port = port
            // The OS can silently remove individual event types that are not authorized.
            var count: UInt32 = 0
            guard CGGetEventTapList(0, nil, &count) == .success, count > 0, count < 4096 else {
                CFMachPortInvalidate(port)
                return false
            }
            var list = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
            guard CGGetEventTapList(count, &list, &count) == .success,
                  list.prefix(Int(count)).contains(where: {
                      $0.tappingProcess == getpid() && $0.enabled && ($0.eventsOfInterest & mask) == mask
                  }) else {
                CFMachPortInvalidate(port)
                return false
            }
            Thread.detachNewThread { [self] in
                let loop = CFRunLoopGetCurrent()!
                guard let port = self.port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { failed(); return }
                let box = LoopBox(loop: loop)
                let start = state.withLock { value in
                    guard !value.stopped else { return false }
                    value.loop = box
                    return true
                }
                if start {
                    CFRunLoopAddSource(loop, source, .commonModes)
                    if !state.withLock({ $0.stopped }) { CFRunLoopRun() }
                    CFRunLoopRemoveSource(loop, source, .commonModes)
                }
            }
            return true
        }

        func stop() {
            let loop = state.withLock { value in
                value.stopped = true
                value.options = Options()
                return value.loop
            }
            if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
            if let loop { CFRunLoopStop(loop.loop); CFRunLoopWakeUp(loop.loop) }
        }

        func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                state.withLock { $0.options = Options() }
                failed()
                return Unmanaged.passUnretained(event)
            }
            let options = state.withLock { $0.options }
            if [.keyDown, .keyUp, .flagsChanged].contains(type),
               let deadline = options.keyboardUntil {
                if ProcessInfo.processInfo.systemUptime < deadline { return nil }
                // Even if the main thread is stalled, the lock expires on the event thread.
                state.withLock { $0.options.keyboardUntil = nil }
                expired()
            }
            if type == .scrollWheel, options.reverseVertical,
               event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
                Self.reverse(event, horizontal: options.reverseHorizontal)
            }
            return Unmanaged.passUnretained(event)
        }

        static func reverse(_ event: CGEvent, horizontal: Bool) {
            let vertical: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1,
                .scrollWheelEventPointDeltaAxis1]
            let horizontalFields: [CGEventField] = [.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2,
                .scrollWheelEventPointDeltaAxis2]
            for field in vertical + (horizontal ? horizontalFields : []) {
                let delta = event.getIntegerValueField(field)
                event.setIntegerValueField(field, value: delta == Int64.min ? Int64.max : -delta)
            }
        }
    }

    private var session: Session?
    private var generation = UUID()
    var onFailure: (() -> Void)?
    var onLockExpired: (() -> Void)?

    func configure(_ options: Options) -> Bool {
        stop()
        guard options.mask != 0 else { return true }
        guard AXIsProcessTrusted() else { return false }
        let token = generation
        let session = Session(options: options, failed: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.onFailure?()
            }
        }, expired: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.onLockExpired?()
            }
        })
        guard session.start() else { return false }
        self.session = session
        return true
    }

    func stop() {
        generation = UUID()
        session?.stop()
        session = nil
    }

    static func reverseDiscreteScroll(_ event: CGEvent, horizontal: Bool) {
        guard event.type == .scrollWheel, event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }
        Session.reverse(event, horizontal: horizontal)
    }
}

import AppKit
import ApplicationServices

/// Owns Accessibility observations on a dedicated run loop. Registering a notification is
/// synchronous IPC, just like reading a window attribute, and must not block AppKit.
@MainActor
final class WindowObserver {
    var onChange: ((pid_t, String) -> Void)?
    var onGeometryChange: ((pid_t) -> Void)?
    var onDestroyed: ((pid_t, AXUIElement) -> Void)?
    private var desiredPIDs: Set<pid_t> = []
    private var stopped = false
    private lazy var worker = Worker { [weak self] pid, notification, destroyed in
        Task { @MainActor [weak self] in
            guard let self, !self.stopped, self.desiredPIDs.contains(pid) else { return }
            if let destroyed = destroyed?.elements.first { self.onDestroyed?(pid, destroyed) }
            if notification == kAXWindowMovedNotification || notification == kAXWindowResizedNotification {
                self.onGeometryChange?(pid)
            } else {
                self.onChange?(pid, notification)
            }
        }
    }

    func sync(pids: Set<pid_t>) {
        guard !stopped else { return }
        desiredPIDs = pids
        worker.enqueue { worker in worker.sync(pids) }
    }

    func observe(windows: [AppWindow], for pid: pid_t) {
        observe(elements: windows.map(\.element), for: pid)
    }

    func observe(elements: [AXUIElement], for pid: pid_t) {
        guard !stopped, desiredPIDs.contains(pid) else { return }
        let snapshot = UncheckedAXElements(elements: elements)
        worker.enqueue { worker in worker.observe(snapshot.elements, pid: pid) }
    }

    func stopAll() {
        guard !stopped else { return }
        stopped = true
        desiredPIDs = []
        worker.shutdown()
    }

    private final class Worker: @unchecked Sendable {
        private typealias Job = @Sendable (Worker) -> Void
        // The lock protects only scheduling state. AX objects are owned by the run-loop thread.
        private let lock = NSLock()
        private var runLoop: CFRunLoop?
        private var queued: [Job] = []
        private var closed = false
        private var observers: [pid_t: AXObserver] = [:]
        private var observedWindows: [pid_t: [AXUIElement]] = [:]
        private let notify: @Sendable (pid_t, String, UncheckedAXElements?) -> Void

        init(notify: @escaping @Sendable (pid_t, String, UncheckedAXElements?) -> Void) {
            self.notify = notify
            let thread = Thread { [self] in run() }
            thread.name = "DockHarbor AX notifications"
            thread.qualityOfService = .utility
            thread.start()
        }

        private func run() {
            let loop = CFRunLoopGetCurrent()!
            let keepAlive = Port()
            RunLoop.current.add(keepAlive, forMode: .default)
            lock.lock()
            if closed {
                queued.removeAll()
                lock.unlock()
                return
            }
            runLoop = loop
            let initial = queued
            queued.removeAll()
            for job in initial {
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in
                    if !isClosed { job(self) }
                }
            }
            lock.unlock()
            CFRunLoopRun()
            for pid in Array(observers.keys) { stop(pid) }
            lock.withLock { runLoop = nil }
        }

        private var isClosed: Bool { lock.withLock { closed } }

        func enqueue(_ job: @escaping @Sendable (Worker) -> Void) {
            lock.withLock {
                guard !closed else { return }
                guard let loop = runLoop else { queued.append(job); return }
                CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in
                    if !isClosed { job(self) }
                }
                CFRunLoopWakeUp(loop)
            }
        }

        func shutdown() {
            lock.withLock {
                closed = true
                queued.removeAll()
                if let loop = runLoop {
                    CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
                        CFRunLoopStop(CFRunLoopGetCurrent())
                    }
                    CFRunLoopWakeUp(loop)
                }
            }
        }

        func sync(_ pids: Set<pid_t>) {
            for pid in Array(observers.keys) where !pids.contains(pid) { stop(pid) }
            for pid in pids where observers[pid] == nil {
                guard !isClosed else { return }
                start(pid)
            }
        }

        func observe(_ elements: [AXUIElement], pid: pid_t) {
            guard let observer = observers[pid] else { return }
            let known = observedWindows[pid] ?? []
            let unwatched = elements.filter { element in !known.contains { CFEqual($0, element) } }
            let context = Unmanaged.passUnretained(self).toOpaque()
            for element in unwatched {
                guard !isClosed else { return }
                AXUIElementSetMessagingTimeout(element, WindowService.messagingTimeout)
                for name in [kAXUIElementDestroyedNotification, kAXTitleChangedNotification,
                             kAXWindowMovedNotification, kAXWindowResizedNotification] {
                    AXObserverAddNotification(observer, element, name as CFString, context)
                }
            }
            observedWindows[pid] = elements
        }

        private func start(_ pid: pid_t) {
            var created: AXObserver?
            guard AXObserverCreate(pid, Self.callback, &created) == .success, let observer = created else { return }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, WindowService.messagingTimeout)
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification,
                         kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                         kAXSheetCreatedNotification] {
                AXObserverAddNotification(observer, application, name as CFString, context)
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
            observers[pid] = observer
        }

        private func stop(_ pid: pid_t) {
            guard let observer = observers.removeValue(forKey: pid) else { return }
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
            observedWindows.removeValue(forKey: pid)
        }

        private static let callback: AXObserverCallback = { observer, element, notification, context in
            guard let context else { return }
            let worker = Unmanaged<Worker>.fromOpaque(context).takeUnretainedValue()
            guard !worker.isClosed,
                  let pid = worker.observers.first(where: { CFEqual($0.value, observer) })?.key else { return }
            let destroyed = notification as String == kAXUIElementDestroyedNotification
                ? UncheckedAXElements(elements: [element]) : nil
            worker.notify(pid, notification as String, destroyed)
        }
    }
}

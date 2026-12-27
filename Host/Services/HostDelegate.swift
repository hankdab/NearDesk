import AppKit
import Combine

/// No view lifetime participates in this state. In particular, closing
/// the preferences window cannot drop the lock and sleep observers.
struct HostAvailability {
    enum Event { case launch, lock, unlock, sleep, wake, resign, resume, quit }
    private var locked = false
    private var sleeping = false
    private var current = true
    private var launched = false
    private var terminated = false
    var available: Bool { launched && !terminated && !locked && !sleeping && current }

    mutating func accept(_ event: Event) -> Bool? {
        let wasAvailable = available
        switch event {
        case .launch: launched = true
        case .lock: locked = true
        case .unlock: locked = false; sleeping = false
        case .sleep: sleeping = true
        case .wake: sleeping = false
        case .resign: current = false
        case .resume: current = true
        case .quit: terminated = true
        }
        return wasAvailable == available ? nil : available
    }
}

@MainActor
final class HostDelegate: NSObject, NSApplicationDelegate {
    let model = HostModel()
    private var availability = HostAvailability()
    private var subscriptions = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(workspace, NSWorkspace.willSleepNotification, .sleep)
        observe(workspace, NSWorkspace.screensDidSleepNotification, .sleep)
        observe(workspace, NSWorkspace.didWakeNotification, .wake)
        observe(workspace, NSWorkspace.screensDidWakeNotification, .wake)
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification, .resign)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification, .resume)
        observe(distributed, Notification.Name("com.apple.screenIsLocked"), .lock)
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlock)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.model.displayChanged() }
            .store(in: &subscriptions)
        if !HostModel.interactiveConsole() { apply(.lock) }
        apply(.launch)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        subscriptions.removeAll()
        apply(.quit)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: HostAvailability.Event) {
        center.publisher(for: name).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.apply(event) }
            .store(in: &subscriptions)
    }

    private func apply(_ event: HostAvailability.Event) {
        guard let shouldRun = availability.accept(event) else { return }
        if shouldRun { model.resumeDiscovery() } else { model.suspendDiscovery() }
    }
}

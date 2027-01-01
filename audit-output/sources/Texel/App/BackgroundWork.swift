import BackgroundTasks
import UIKit
import UserNotifications

/// A long job the player started, such as unpacking a texture pack or reading a batch of games. On iOS 26 and later it
/// keeps running after the player leaves Texel: iOS shows its title, step and progress on the Lock Screen and in a
/// banner, with a button to stop it. Earlier versions get the usual short background time, so the job pauses until the
/// player comes back. Either way, a job that ends while Texel is in the background posts a notification when the
/// player allowed them.
///
/// Create one when the job starts and call `finish` exactly once when it ends, whatever the outcome.
final class BackgroundWork: @unchecked Sendable {
    /// Whether jobs keep running once the player leaves Texel, so screens can say "you can leave".
    static var keepsRunningInBackground: Bool {
        if #available(iOS 26.0, *) { return !ProcessInfo.processInfo.isiOSAppOnMac }
        return false
    }

    private let lock = NSLock()
    private let title: String
    private var subtitle: String
    private var fraction: Double?
    private var stopped = false
    private var finished = false
    private var stopHandlers: [@Sendable () -> Void] = []
    /// The system's task once iOS starts it (a BGContinuedProcessingTask, kept untyped for iOS 18).
    private var systemTask: AnyObject?
    private var shortTask: UIBackgroundTaskIdentifier = .invalid

    private static let steps: Int64 = 1000

    init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
        shortTask = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in self?.endShortTask() }
        if Self.keepsRunningInBackground, #available(iOS 26.0, *) { submit() }
    }

    /// True once the system or the player stopped the job. Long loops check it between steps.
    var isStopped: Bool { lock.withLock { stopped } }

    /// Runs `handler` when the job is stopped (at once if it already was), on whatever thread stops it.
    func onStop(_ handler: @escaping @Sendable () -> Void) {
        let already = lock.withLock {
            if !stopped { stopHandlers.append(handler) }
            return stopped
        }
        if already { handler() }
    }

    /// The current step and how far along the whole job is (0...1), or nil when that isn't known.
    func update(subtitle: String, fraction: Double?) {
        let (task, changed) = lock.withLock { () -> (AnyObject?, Bool) in
            let changed = subtitle != self.subtitle
            self.subtitle = subtitle
            if let fraction { self.fraction = min(max(fraction, 0), 1) }
            return (systemTask, changed)
        }
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            apply(to: task, retitle: changed)
        }
    }

    /// Ends the job. `message` is the notification text when Texel is in the background; nil posts none.
    func finish(success: Bool, message: String?) {
        let task = lock.withLock { () -> AnyObject? in
            guard !finished else { return nil }
            finished = true
            return systemTask
        }
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Self.steps
            task.setTaskCompleted(success: success)
        }
        if let message { Self.notifyIfAway(title: title, body: message) }
        DispatchQueue.main.async { self.endShortTask() }
    }

    private func stop() {
        let handlers = lock.withLock { () -> [@Sendable () -> Void] in
            guard !stopped else { return [] }
            stopped = true
            defer { stopHandlers = [] }
            return stopHandlers
        }
        handlers.forEach { $0() }
    }

    private func endShortTask() {
        let id = lock.withLock { () -> UIBackgroundTaskIdentifier in
            defer { shortTask = .invalid }
            return shortTask
        }
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    @available(iOS 26.0, *)
    private func submit() {
        // Info.plist allows "<bundle id>.work.*"; each job gets its own identifier, registered once.
        let identifier = (Bundle.main.bundleIdentifier ?? "app.texel.emulator") + ".work." + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
            guard let task = task as? BGContinuedProcessingTask, let self else {
                task.setTaskCompleted(success: false)
                return
            }
            self.attach(task)
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Start now or not at all: a queued job would start after this one already ended.
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            NSLog("BackgroundWork: iOS didn't take %@: %@", title, error.localizedDescription)
        }
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask) {
        task.expirationHandler = { [weak self] in self?.stop() }
        task.progress.totalUnitCount = Self.steps
        let done = lock.withLock { () -> Bool in
            if !finished { systemTask = task }
            return finished
        }
        if done {
            task.progress.completedUnitCount = Self.steps
            task.setTaskCompleted(success: true)
        } else {
            apply(to: task, retitle: true)
        }
    }

    @available(iOS 26.0, *)
    private func apply(to task: BGContinuedProcessingTask, retitle: Bool) {
        let (subtitle, fraction) = lock.withLock { (subtitle, fraction) }
        if let fraction { task.progress.completedUnitCount = Int64(fraction * Double(Self.steps)) }
        if retitle { task.updateTitle(title, subtitle: subtitle) }
    }

    /// A local notification, only while Texel isn't on screen and only if the player already allowed notifications.
    private static func notifyIfAway(title: String, body: String) {
        DispatchQueue.main.async {
            guard UIApplication.shared.applicationState != .active else { return }
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                guard [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else { return }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                center.add(UNNotificationRequest(identifier: "work-" + UUID().uuidString, content: content, trigger: nil))
            }
        }
    }
}

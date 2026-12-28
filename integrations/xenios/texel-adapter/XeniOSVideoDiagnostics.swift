import Darwin
import Foundation
import GameController
import UIKit

/// On-device diagnostic file for users who cannot attach Xcode or macOS Console.
enum XeniOSVideoDiagnostics {
    private static let writeLock = NSLock()
    static var fileURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("XeniOS-video-diagnostics.log")
    }

    static func beginSession(gameURL: URL) {
        let header = """
        XeniOS video diagnostics
        Started: \(ISO8601DateFormatter().string(from: Date()))
        Game extension: \(gameURL.pathExtension)
        OS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        ----------------------------------------

        """
        append(header.trimmingCharacters(in: .newlines))
        XeniOSRuntimeWatchdog.shared.start()
    }

    static func append(_ message: String) {
        guard let data = (message + "\n").data(using: .utf8) else { return }
        writeLock.lock()
        defer { writeLock.unlock() }
        do {
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            // Diagnostics must never interfere with launching or playing a game.
        }
    }
}

/// Observes the operating-system controller layer independently of SDL3.
/// This lets the exported log distinguish "iOS did not see the controller"
/// from "iOS saw it, but XeniOS/SDL did not enumerate it".
@MainActor
final class XeniOSControllerDiagnostics: NSObject {
    static let shared = XeniOSControllerDiagnostics()

    private var isMonitoring = false
    private var inputPollingTask: Task<Void, Never>?
    private var lastInputStates: [ObjectIdentifier: String] = [:]

    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidConnect(_:)),
            name: .GCControllerDidConnect,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(controllerDidDisconnect(_:)),
            name: .GCControllerDidDisconnect,
            object: nil
        )

        let controllers = GCController.controllers()
        XeniOSVideoDiagnostics.append(
            "gamecontroller_initial_snapshot count=\(controllers.count)"
        )
        for controller in controllers {
            record(controller, event: "gamecontroller_initial_device")
        }

        inputPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sampleControllerInputs()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stopMonitoring() {
        guard isMonitoring else { return }
        isMonitoring = false
        inputPollingTask?.cancel()
        inputPollingTask = nil
        lastInputStates.removeAll()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func controllerDidConnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else {
            XeniOSVideoDiagnostics.append("gamecontroller_connect_notification_without_controller")
            return
        }
        record(controller, event: "gamecontroller_connected")
    }

    @objc private func controllerDidDisconnect(_ notification: Notification) {
        guard let controller = notification.object as? GCController else {
            XeniOSVideoDiagnostics.append("gamecontroller_disconnect_notification_without_controller")
            return
        }
        record(controller, event: "gamecontroller_disconnected")
    }

    private func record(_ controller: GCController, event: String) {
        let name = controller.vendorName ?? "unknown"
        let detail = [
            "name=\(name)",
            "category=\(controller.productCategory)",
            "attached=\(controller.isAttachedToDevice)",
            "snapshot=\(controller.isSnapshot)",
            "player_index=\(controller.playerIndex.rawValue)",
            "extended_gamepad=\(controller.extendedGamepad != nil)",
            "standard_gamepad=\(controller.gamepad != nil)",
            "micro_gamepad=\(controller.microGamepad != nil)"
        ].joined(separator: " ")
        XeniOSVideoDiagnostics.append("\(event) \(detail)")
    }

    private func sampleControllerInputs() {
        let controllers = GCController.controllers()
        let connectedIDs = Set(controllers.map { ObjectIdentifier($0) })
        lastInputStates = lastInputStates.filter { connectedIDs.contains($0.key) }

        for controller in controllers {
            let state = inputState(for: controller)
            let identifier = ObjectIdentifier(controller)
            guard lastInputStates[identifier] != state else { continue }
            lastInputStates[identifier] = state
            let name = controller.vendorName ?? "unknown"
            XeniOSVideoDiagnostics.append(
                "gamecontroller_profile_state name=\(name) \(state)"
            )
        }
    }

    private func inputState(for controller: GCController) -> String {
        if let profile = controller.extendedGamepad {
            return [
                "profile=extended",
                "a=\(pressed(profile.buttonA))",
                "b=\(pressed(profile.buttonB))",
                "x=\(pressed(profile.buttonX))",
                "y=\(pressed(profile.buttonY))",
                "up=\(pressed(profile.dpad.up))",
                "down=\(pressed(profile.dpad.down))",
                "left=\(pressed(profile.dpad.left))",
                "right=\(pressed(profile.dpad.right))",
                "menu=\(pressed(profile.buttonMenu))",
                "options=\(pressed(profile.buttonOptions))",
                "lb=\(pressed(profile.leftShoulder))",
                "rb=\(pressed(profile.rightShoulder))",
                "lt=\(axis(profile.leftTrigger.value))",
                "rt=\(axis(profile.rightTrigger.value))",
                "lx=\(axis(profile.leftThumbstick.xAxis.value))",
                "ly=\(axis(profile.leftThumbstick.yAxis.value))",
                "rx=\(axis(profile.rightThumbstick.xAxis.value))",
                "ry=\(axis(profile.rightThumbstick.yAxis.value))"
            ].joined(separator: " ")
        }
        if let profile = controller.gamepad {
            return [
                "profile=standard",
                "a=\(pressed(profile.buttonA))",
                "b=\(pressed(profile.buttonB))",
                "x=\(pressed(profile.buttonX))",
                "y=\(pressed(profile.buttonY))",
                "up=\(pressed(profile.dpad.up))",
                "down=\(pressed(profile.dpad.down))",
                "left=\(pressed(profile.dpad.left))",
                "right=\(pressed(profile.dpad.right))"
            ].joined(separator: " ")
        }
        if let profile = controller.microGamepad {
            return [
                "profile=micro",
                "a=\(pressed(profile.buttonA))",
                "x=\(pressed(profile.buttonX))",
                "up=\(pressed(profile.dpad.up))",
                "down=\(pressed(profile.dpad.down))",
                "left=\(pressed(profile.dpad.left))",
                "right=\(pressed(profile.dpad.right))"
            ].joined(separator: " ")
        }
        return "profile=none"
    }

    private func pressed(_ button: GCControllerButtonInput?) -> Int {
        button?.isPressed == true ? 1 : 0
    }

    private func axis(_ value: Float) -> String {
        String(format: "%.2f", value)
    }
}


/// Periodically records process liveness and memory so the last durable entry
/// survives an abrupt LiveContainer termination or an iOS memory kill.
private final class XeniOSRuntimeWatchdog {
    static let shared = XeniOSRuntimeWatchdog()

    private let queue = DispatchQueue(label: "Texel.XeniOS.RuntimeDiagnostics", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    func start() {
        guard timer == nil else { return }

        let center = NotificationCenter.default
        for name in [
            UIApplication.didReceiveMemoryWarningNotification,
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
            UIApplication.didBecomeActiveNotification
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                XeniOSVideoDiagnostics.append(
                    "runtime_lifecycle event=\(notification.name.rawValue) timestamp=\(ISO8601DateFormatter().string(from: Date()))"
                )
            })
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + .seconds(1), repeating: .seconds(2), leeway: .milliseconds(250))
        source.setEventHandler { [weak self] in self?.recordSnapshot() }
        timer = source
        source.resume()
        XeniOSVideoDiagnostics.append("runtime_watchdog_started interval_seconds=2")
    }

    private func recordSnapshot() {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(MACH_TASK_BASIC_INFO),
                    rebound,
                    &count
                )
            }
        }

        if result == KERN_SUCCESS {
            let residentMB = Double(info.resident_size) / 1_048_576.0
            let virtualMB = Double(info.virtual_size) / 1_048_576.0
            XeniOSVideoDiagnostics.append(
                String(
                    format: "runtime_heartbeat uptime=%.1f resident_mb=%.1f virtual_mb=%.1f suspend_count=%d",
                    ProcessInfo.processInfo.systemUptime,
                    residentMB,
                    virtualMB,
                    Int(info.suspend_count)
                )
            )
        } else {
            XeniOSVideoDiagnostics.append(
                "runtime_heartbeat uptime=\(ProcessInfo.processInfo.systemUptime) task_info_error=\(result)"
            )
        }
    }
}

import Foundation
import GameController

/// On-device diagnostic file for users who cannot attach Xcode or macOS Console.
enum XeniOSVideoDiagnostics {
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
        try? header.data(using: .utf8)?.write(to: fileURL, options: .atomic)
    }

    static func append(_ message: String) {
        guard let data = (message + "\n").data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? data.write(to: fileURL, options: .atomic)
            return
        }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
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

        if let profile = controller.extendedGamepad {
            profile.valueChangedHandler = { controller, element in
                let controllerName = controller.vendorName ?? "unknown"
                XeniOSVideoDiagnostics.append(
                    "gamecontroller_input name=\(controllerName) element_type=\(String(describing: type(of: element))) analog=\(element.isAnalog)"
                )
            }
        } else if let profile = controller.gamepad {
            profile.valueChangedHandler = { controller, element in
                let controllerName = controller.vendorName ?? "unknown"
                XeniOSVideoDiagnostics.append(
                    "gamecontroller_input name=\(controllerName) element_type=\(String(describing: type(of: element))) analog=\(element.isAnalog)"
                )
            }
        } else if let profile = controller.microGamepad {
            profile.valueChangedHandler = { controller, element in
                let controllerName = controller.vendorName ?? "unknown"
                XeniOSVideoDiagnostics.append(
                    "gamecontroller_input name=\(controllerName) element_type=\(String(describing: type(of: element))) analog=\(element.isAnalog)"
                )
            }
        }
    }
}

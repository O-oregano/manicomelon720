import Foundation
import UIKit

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
        Device: \(UIDevice.current.model)
        iOS: \(UIDevice.current.systemVersion)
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

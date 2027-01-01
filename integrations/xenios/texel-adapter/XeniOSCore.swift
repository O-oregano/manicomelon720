import Darwin
import Foundation
import OSLog
import UIKit

/// Nonisolated availability check so Texel's launch eligibility remains synchronous.
enum XeniOSFrameworkAvailability {
    static var isInstalled: Bool {
        let binary = Bundle.main.bundleURL.appendingPathComponent("Frameworks/XeniOS.framework/XeniOS")
        return FileManager.default.fileExists(atPath: binary.path)
    }
}

/// Swift owner for the opaque XeniOS C ABI session.
/// Add this file and the C++ bridge framework to Texel's iOS target when integrating the engine.
@MainActor
final class XeniOSCore {
    private static let videoLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Texel",
        category: "XeniOS.Video"
    )
    enum CoreError: LocalizedError {
        case missingFramework
        case missingSymbol(String)
        case engineFailure(String, Int32)
        case invalidState
        case missingXeFu

        var errorDescription: String? {
            switch self {
            case .missingFramework:
                return "The XeniOS engine framework is not installed in this build."
            case .missingSymbol(let name):
                return "The XeniOS engine is missing the symbol \(name)."
            case .engineFailure(let operation, let code):
                return "XeniOS \(operation) failed (\(code))."
            case .invalidState:
                return "The XeniOS session is not in the required state."
            case .missingXeFu:
                return "Xbox original necesita los archivos XeFu de compatibilidad. Impórtalos desde Ajustes > System files > Xbox original · XeFu."
            }
        }
    }

    private typealias ABIVersion = @convention(c) () -> UInt32
    private typealias Create = @convention(c) (
        UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
        UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?
    ) -> Int32
    private typealias NotifyLayout = @convention(c) (OpaquePointer?) -> Int32
    private typealias Attach = @convention(c) (
        OpaquePointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> Int32
    private typealias Initialize = @convention(c) (OpaquePointer?, UInt8) -> Int32
    private typealias LaunchForPlatform = @convention(c) (
        OpaquePointer?, UnsafePointer<CChar>?, UInt8
    ) -> Int32
    private typealias Detach = @convention(c) (OpaquePointer?) -> Int32
    private typealias Destroy = @convention(c) (OpaquePointer?) -> Int32
    private typealias XeFuReady = @convention(c) () -> UInt8
    private typealias SetXeFuStorageRoot = @convention(c) (UnsafePointer<CChar>?) -> Int32
    private typealias ShowXboxMenu = @convention(c) (OpaquePointer?) -> Int32
    private typealias HideXboxMenu = @convention(c) (OpaquePointer?) -> Int32
    private typealias SetUserPaused = @convention(c) (OpaquePointer?, UInt8) -> Int32

    private let handle: UnsafeMutableRawPointer
    private let abiVersion: ABIVersion
    private let createSession: Create
    private let attachView: Attach
    private let notifyLayout: NotifyLayout
    private let initializeSession: Initialize
    private let launchPathForPlatform: LaunchForPlatform
    private let detachView: Detach
    private let destroySession: Destroy
    private let xeFuReady: XeFuReady
    private let setXeFuStorageRoot: SetXeFuStorageRoot
    private let showXboxMenuFunction: ShowXboxMenu
    private let hideXboxMenuFunction: HideXboxMenu
    private let setUserPausedFunction: SetUserPaused
    private var session: OpaquePointer?
    private var attached = false
    private var initialized = false

    /// Load the embedded iOS framework from the app's Frameworks directory.
    /// Keep PrivateFrameworks as a fallback for hosts that package it there.
    init(storagePath: String, contentPath: String, cachePath: String, commandLine: String? = nil) throws {
        let candidates = [
            Bundle.main.bundleURL.appendingPathComponent("Frameworks/XeniOS.framework/XeniOS"),
            Bundle.main.privateFrameworksURL?.appendingPathComponent("XeniOS.framework/XeniOS")
        ].compactMap { $0 }

        var loaded: UnsafeMutableRawPointer?
        for url in candidates {
            loaded = dlopen(url.path, RTLD_NOW | RTLD_LOCAL)
            if loaded != nil { break }
        }
        guard let loaded else {
            throw CoreError.missingFramework
        }
        handle = loaded

        func symbol<T>(_ name: String, as: T.Type) throws -> T {
            guard let pointer = dlsym(loaded, name) else {
                throw CoreError.missingSymbol(name)
            }
            return unsafeBitCast(pointer, to: T.self)
        }

        abiVersion = try symbol("xe_texel_abi_version", as: ABIVersion.self)
        createSession = try symbol("xe_texel_session_create", as: Create.self)
        attachView = try symbol("xe_texel_session_attach_ios_view", as: Attach.self)
        notifyLayout = try symbol("xe_texel_session_notify_layout_changed", as: NotifyLayout.self)
        initializeSession = try symbol("xe_texel_session_initialize", as: Initialize.self)
        launchPathForPlatform = try symbol(
            "xe_texel_session_launch_path_for_platform", as: LaunchForPlatform.self
        )
        detachView = try symbol("xe_texel_session_detach_ios_view", as: Detach.self)
        destroySession = try symbol("xe_texel_session_destroy_checked", as: Destroy.self)
        xeFuReady = try symbol("xe_texel_xefu_is_ready", as: XeFuReady.self)
        setXeFuStorageRoot = try symbol("xe_texel_xefu_set_storage_root", as: SetXeFuStorageRoot.self)
        showXboxMenuFunction = try symbol("xe_texel_session_show_xbox_menu", as: ShowXboxMenu.self)
        hideXboxMenuFunction = try symbol("xe_texel_session_hide_xbox_menu", as: HideXboxMenu.self)
        setUserPausedFunction = try symbol("xe_texel_session_set_user_paused", as: SetUserPaused.self)

        Self.videoLogger.notice("Framework loaded; C ABI version=\(self.abiVersion(), privacy: .public)")
        guard abiVersion() == 5 else {
            throw CoreError.engineFailure("ABI version check", Int32(abiVersion()))
        }

        // XeFu's official path resolver reads cvars::storage_root. Set it on every
        // player launch, before the emulator session is created, even if Settings
        // has never been opened in this app process.
        let storageRootResult = storagePath.withCString { setXeFuStorageRoot($0) }
        guard storageRootResult == 0 else {
            throw CoreError.engineFailure("XeFu storage root configuration", storageRootResult)
        }

        var created: OpaquePointer?
        let result = storagePath.withCString { storage in
            contentPath.withCString { content in
                cachePath.withCString { cache in
                    withUnsafeMutablePointer(to: &created) { output in
                        if let commandLine {
                            return commandLine.withCString {
                                createSession($0, storage, content, cache, output)
                            }
                        }
                        return createSession(nil, storage, content, cache, output)
                    }
                }
            }
        }
        guard result == 0, let created else {
            throw CoreError.engineFailure("session creation", result)
        }
        session = created
        Self.videoLogger.notice("Session created successfully")
    }

    /// Call on the UIKit main thread after the surface is in the view hierarchy.
    func attach(surface: XeniOSSurfaceView, viewController: UIViewController) throws {
        guard let session, !attached, surface.window != nil else { throw CoreError.invalidState }
        let layer = surface.metalLayer
        XeniOSVideoDiagnostics.append("Swift: before C ABI attach; view=\(Unmanaged.passUnretained(surface).toOpaque()); window=attached; layer=\(Unmanaged.passUnretained(layer).toOpaque()); device=\(layer.device?.name ?? "nil"); pixelFormat=\(layer.pixelFormat.rawValue); bounds=\(NSCoder.string(for: surface.bounds)); drawableSize=\(NSCoder.string(for: layer.drawableSize)); contentsScale=\(surface.contentScaleFactor)")
        Self.videoLogger.notice("Attaching iOS surface; device=\(layer.device?.name ?? "nil", privacy: .public), pixelFormat=\(layer.pixelFormat.rawValue, privacy: .public), bounds=\(NSCoder.string(for: surface.bounds), privacy: .public), drawableSize=\(NSCoder.string(for: layer.drawableSize), privacy: .public)")
        let result = attachView(
            session,
            Unmanaged.passUnretained(surface).toOpaque(),
            Unmanaged.passUnretained(viewController).toOpaque()
        )
        XeniOSVideoDiagnostics.append("Swift: C ABI attach returned \(result)")
        guard result == 0 else { throw CoreError.engineFailure("view attachment", result) }
        attached = true
        XeniOSVideoDiagnostics.append("Swift: C ABI attach succeeded; layer device=\(layer.device?.name ?? "nil"); drawableSize=\(NSCoder.string(for: layer.drawableSize)); bounds=\(NSCoder.string(for: surface.bounds))")
        Self.videoLogger.notice("iOS surface attachment succeeded")
    }

    /// The C++ bridge currently selects Xenia's ARM64 backend when useInterpreter is false.
    func initialize(useInterpreter: Bool = false) throws {
        guard let session, attached, !initialized else { throw CoreError.invalidState }
        Self.videoLogger.notice("Initializing XeniOS; interpreter=\(useInterpreter, privacy: .public)")
        let result = initializeSession(session, useInterpreter ? 1 : 0)
        XeniOSVideoDiagnostics.append("Swift: C ABI initialize returned \(result)")
        guard result == 0 else { throw CoreError.engineFailure("engine initialization", result) }
        initialized = true
        Self.videoLogger.notice("XeniOS initialization succeeded")
    }

    func launch(gameURL: URL, platform: UInt8 = 0) throws {
        guard let session, initialized else { throw CoreError.invalidState }
        Self.videoLogger.notice("Launching title; platform=\(platform, privacy: .public), extension=\(gameURL.pathExtension, privacy: .public)")
        let result = gameURL.path.withCString {
            launchPathForPlatform(session, $0, platform)
        }
        XeniOSVideoDiagnostics.append("Swift: C ABI launch returned \(result)")
        guard result == 0 else { throw CoreError.engineFailure("game launch", result) }
        Self.videoLogger.notice("Game launch request accepted")
    }

    /// Forward UIKit bounds changes, including device rotation, to XeniOS' iOSWindow.
    func notifyLayoutChanged() {
        guard let session, attached else { return }
        let result = notifyLayout(session)
        if result != 0 {
            XeniOSVideoDiagnostics.append("Swift: layout notification returned \(result)")
        }
    }

    /// Detach before removing or releasing the UIKit surface.
    func stop() throws {
        guard let session else { return }
        let result = detachView(session)
        guard result == 0 else { throw CoreError.engineFailure("view detachment", result) }
        attached = false
        initialized = false
    }

    /// Explicitly destroy the C++ session before releasing the host view controller.
    func destroy() throws {
        guard let session else { return }
        let result = destroySession(session)
        guard result == 0 else {
            throw CoreError.engineFailure("checked session destruction", result)
        }
        self.session = nil
        attached = false
        initialized = false
    }

    func showXboxMenu() {
        guard let session else { return }
        let result = showXboxMenuFunction(session)
        if result != 0 { XeniOSVideoDiagnostics.append("Swift: native Xbox menu request returned \(result)") }
    }

    func hideXboxMenu() {
        guard let session else { return }
        let result = hideXboxMenuFunction(session)
        if result != 0 { XeniOSVideoDiagnostics.append("Swift: native Xbox menu hide returned \(result)") }
    }

    func setUserPaused(_ paused: Bool) {
        guard let session else { return }
        let result = setUserPausedFunction(session, paused ? 1 : 0)
        if result != 0 { XeniOSVideoDiagnostics.append("Swift: user pause request returned \(result)") }
    }

    /// Check whether XeniOS has the XeFu Xbox-original compatibility launcher installed.
    /// Call after initialize(), once XeniOS has configured its storage paths.
    func originalXboxCompatibilityReady() throws -> Bool {
        guard initialized else { throw CoreError.invalidState }
        return xeFuReady() != 0
    }

    // Keep the dlopen handle alive for every function pointer and session in this object.
    // Do not dlclose it while the engine may still have worker threads or callbacks.
    func keepFrameworkLoaded() { _ = handle }
}

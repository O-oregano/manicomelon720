import OSLog
import SwiftUI
import UIKit

/// Dedicated Texel player for Xbox Original and Xbox 360 titles. The game file has already been copied
/// into Texel's Documents/Games library by GameImporter.
struct XeniOSPlayerView: View {
    let game: Game
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    @State private var showXboxMenuAction: (() -> Void)?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            XeniOSPlayerControllerRepresentable(
                gameURL: library.fileURL(for: game),
                requiresXeFu: game.system == .xbox,
                platformHint: game.system == .xbox ? 1 : (game.system == .xbox360 ? 2 : 0),
                onFailure: { failure = $0 },
                onShowXboxMenuReady: { showXboxMenuAction = $0 }
            )
            .ignoresSafeArea()

            if let failure {
                VStack(spacing: 12) {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 34))
                    Text("XeniOS could not start this game")
                        .font(.headline)
                    Text(failure)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                .foregroundStyle(.white)
                .padding(24)
                .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 18))
                .padding(24)
            }
        }
        .overlay(alignment: .topTrailing) {
            ShareLink(item: XeniOSVideoDiagnostics.fileURL) {
                Label("Compartir diagnóstico", systemImage: "square.and.arrow.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.72), in: Capsule())
            }
            .accessibilityLabel("Compartir diagnóstico de XeniOS y controles")
            .padding(.top, 12)
            .padding(.trailing, 14)
        }
        .overlay(alignment: .topLeading) {
            Button { showXboxMenuAction?() } label: {
                Label("Menú XeniOS", systemImage: "pause.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.yellow, in: Capsule())
            }
            .accessibilityLabel("Abrir el menú nativo de XeniOS")
            .padding(.top, 12)
            .padding(.leading, 14)
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("TexelXeniOSExitToLibrary"))) { _ in
            XeniOSVideoDiagnostics.append("Swift: exit-to-library notification received; dismiss requested")
            dismiss()
        }
        .background(.black)
        .interactiveDismissDisabled()
    }
}

@MainActor
private struct XeniOSPlayerControllerRepresentable: UIViewControllerRepresentable {
    let gameURL: URL
    let requiresXeFu: Bool
    let platformHint: UInt8
    let onFailure: (String) -> Void
    let onShowXboxMenuReady: (@escaping () -> Void) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(gameURL: gameURL, requiresXeFu: requiresXeFu, platformHint: platformHint, onFailure: onFailure)
    }

    func makeUIViewController(context: Context) -> XeniOSHostViewController {
        let controller = XeniOSHostViewController()
        controller.onLayoutChanged = { [weak coordinator = context.coordinator] in
            coordinator?.layoutChanged()
        }
        DispatchQueue.main.async {
            onShowXboxMenuReady { [weak coordinator = context.coordinator] in
                coordinator?.showXboxMenu()
            }
        }
        controller.onDidAppear = { [weak controller, weak coordinator = context.coordinator] in
            guard let controller, let coordinator else { return }
            coordinator.start(surface: controller.surface, viewController: controller)
        }
        return controller
    }

    func updateUIViewController(_ controller: XeniOSHostViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: XeniOSHostViewController, coordinator: Coordinator) {
        XeniOSVideoDiagnostics.append("Swift: XeniOS player representable dismantling")
        coordinator.stop()
        controller.onDidAppear = nil
    }

    @MainActor
    final class Coordinator {
        private let videoLogger = Logger(
            subsystem: Bundle.main.bundleIdentifier ?? "Texel",
            category: "XeniOS.Video"
        )
        private let gameURL: URL
        private let requiresXeFu: Bool
        private let platformHint: UInt8
        private let onFailure: (String) -> Void
        private var core: XeniOSCore?
        private var started = false

        init(gameURL: URL, requiresXeFu: Bool, platformHint: UInt8, onFailure: @escaping (String) -> Void) {
            self.gameURL = gameURL
            self.requiresXeFu = requiresXeFu
            self.platformHint = platformHint
            self.onFailure = onFailure
        }

        func start(surface: XeniOSSurfaceView, viewController: UIViewController) {
            guard !started else { return }
            XeniOSVideoDiagnostics.beginSession(gameURL: gameURL)
            XeniOSControllerDiagnostics.shared.startMonitoring()
            XeniOSVideoDiagnostics.append("Swift: player start requested; surface window=\(surface.window == nil ? "nil" : "attached")")
            videoLogger.notice("Player coordinator start requested; surface window=\(surface.window == nil ? "nil" : "attached", privacy: .public)")
            do {
                let fileManager = FileManager.default
                let support = try fileManager.url(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: true
                ).appendingPathComponent("XeniOS", isDirectory: true)

                let storage = support.appendingPathComponent("Storage", isDirectory: true)
                let content = support.appendingPathComponent("Content", isDirectory: true)
                let cache = support.appendingPathComponent("Cache", isDirectory: true)
                for directory in [storage, content, cache] {
                    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                }

                guard fileManager.fileExists(atPath: gameURL.path) else {
                    throw XeniOSCore.CoreError.engineFailure("game file lookup", -1)
                }

                let engine = try XeniOSCore(
                    storagePath: storage.path,
                    contentPath: content.path,
                    cachePath: cache.path
                )
                core = engine
                try engine.attach(surface: surface, viewController: viewController)
                videoLogger.notice("Stage complete: surface attached")
                XeniOSVideoDiagnostics.append("Swift: surface attached")
                try engine.initialize()
                videoLogger.notice("Stage complete: engine initialized")
                XeniOSVideoDiagnostics.append("Swift: engine initialized")
                if requiresXeFu {
                    let compatibilityReady = try engine.originalXboxCompatibilityReady()
                    guard compatibilityReady else {
                        throw XeniOSCore.CoreError.missingXeFu
                    }
                }
                try engine.launch(gameURL: gameURL, platform: platformHint)
                videoLogger.notice("Stage complete: game launch accepted")
                XeniOSVideoDiagnostics.append("Swift: game launch accepted")
                engine.keepFrameworkLoaded()
                started = true
            } catch {
                XeniOSVideoDiagnostics.append("Swift: startup failed: \(error.localizedDescription)")
                videoLogger.error("Player startup failed: \(error.localizedDescription, privacy: .public)")
                onFailure(error.localizedDescription)
                stop()
            }
        }

        func layoutChanged() {
            core?.notifyLayoutChanged()
        }

        func showXboxMenu() {
            core?.showXboxMenu()
        }

        func stop() {
            XeniOSVideoDiagnostics.append("Swift: player stop requested")
            XeniOSControllerDiagnostics.shared.stopMonitoring()
            guard let core else {
                XeniOSVideoDiagnostics.append("Swift: player stop skipped; no core session")
                return
            }
            do {
                try core.stop()
                XeniOSVideoDiagnostics.append("Swift: C ABI session detach succeeded")
            } catch {
                XeniOSVideoDiagnostics.append("Swift: session detach failed; checked destroy will retry: \(error.localizedDescription)")
                videoLogger.error("XeniOS session detach failed: \(error.localizedDescription, privacy: .public)")
            }
            do {
                try core.destroy()
                self.core = nil
                started = false
                XeniOSVideoDiagnostics.append("Swift: checked session destruction completed")
            } catch {
                // Keep the core/session reference alive rather than discarding a native
                // session whose workers or UIKit resources may not have detached safely.
                XeniOSVideoDiagnostics.append("Swift: checked session destruction refused; native session retained: \(error.localizedDescription)")
                videoLogger.error("XeniOS checked session destruction refused: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

@MainActor
private final class XeniOSHostViewController: UIViewController {
    let surface = XeniOSSurfaceView()
    var onDidAppear: (() -> Void)?
    var onLayoutChanged: (() -> Void)?
    private var lastReportedBounds: CGRect = .null

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        surface.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(surface)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            surface.topAnchor.constraint(equalTo: root.topAnchor),
            surface.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        view = root
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let currentBounds = view.bounds
        guard currentBounds != lastReportedBounds else { return }
        lastReportedBounds = currentBounds
        onLayoutChanged?()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onDidAppear?()
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
}

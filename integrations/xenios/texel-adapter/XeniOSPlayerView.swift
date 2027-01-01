import OSLog
import SwiftUI
import UIKit

/// Dedicated Texel player for Xbox Original and Xbox 360 titles. The game file has already been copied
/// into Texel's Documents/Games library by GameImporter.
struct XeniOSPlayerView: View {
    let game: Game
    let onExit: () -> Void
    @Environment(LibraryStore.self) private var library
    @State private var failure: String?
    @State private var showingTexelMenu = false
    @State private var shouldExitToLibrary = false
    @State private var showXboxMenuAction: (() -> Void)?
    @State private var setPausedAction: ((Bool) -> Void)?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            XeniOSPlayerControllerRepresentable(
                gameURL: library.fileURL(for: game),
                requiresXeFu: game.system == .xbox,
                platformHint: game.system == .xbox ? 1 : (game.system == .xbox360 ? 2 : 0),
                onFailure: { failure = $0 },
                onShowXboxMenuReady: { showXboxMenuAction = $0 },
                onPauseReady: { setPausedAction = $0 }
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
            HStack(spacing: 8) {
                Button { showingTexelMenu = true } label: {
                    Label("Pause", systemImage: "pause.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(.black.opacity(0.72), in: Capsule())
                }
                Button { showXboxMenuAction?() } label: {
                    Label("Home", systemImage: "house.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.yellow, in: Capsule())
                }
            }
            .padding(.top, 12)
            .padding(.leading, 14)
        }
        .sheet(isPresented: $showingTexelMenu, onDismiss: {
            setPausedAction?(false)
            if shouldExitToLibrary {
                shouldExitToLibrary = false
                onExit()
            }
        }) {
            NavigationStack {
                List {
                    Section {
                        Button {
                            showingTexelMenu = false
                        } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                    }
                    Section {
                        Button(role: .destructive) {
                            // Dismiss the sheet first; then dismiss Texel's full-screen player.
                            shouldExitToLibrary = true
                            showingTexelMenu = false
                        } label: {
                            Label("Return to library", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
                .navigationTitle("Texel")
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
            .onAppear { setPausedAction?(true) }
        }
        .background(.black)
    }
}

@MainActor
private struct XeniOSPlayerControllerRepresentable: UIViewControllerRepresentable {
    let gameURL: URL
    let requiresXeFu: Bool
    let platformHint: UInt8
    let onFailure: (String) -> Void
    let onShowXboxMenuReady: (@escaping () -> Void) -> Void
    let onPauseReady: (@escaping (Bool) -> Void) -> Void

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
            onPauseReady { [weak coordinator = context.coordinator] paused in
                coordinator?.setUserPaused(paused)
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

        func setUserPaused(_ paused: Bool) {
            core?.setUserPaused(paused)
        }

        func stop() {
            XeniOSVideoDiagnostics.append("Swift: player stop requested")
            XeniOSControllerDiagnostics.shared.stopMonitoring()
            guard let core else {
                XeniOSVideoDiagnostics.append("Swift: player stop skipped; no core session")
                return
            }
            // Native destroy performs the checked detach. Do not detach twice.
            for attempt in 1...2 {
                do {
                    try core.destroy()
                    self.core = nil
                    started = false
                    XeniOSVideoDiagnostics.append("Swift: checked session destruction completed on attempt \(attempt)")
                    return
                } catch {
                    XeniOSVideoDiagnostics.append("Swift: checked session destruction attempt \(attempt) failed; native session retained: \(error.localizedDescription)")
                    videoLogger.error("XeniOS checked session destruction attempt \(attempt) failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            // Keep the core/session reference alive if both checked attempts fail.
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

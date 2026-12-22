import Metal
import OSLog
import UIKit

/// Texel-owned UIView backed by CAMetalLayer.
/// XeniOS' Metal presenter owns the drawable size and updates it for the guest
/// render target. This view only guarantees that the layer has a usable Metal
/// device and pixel format before the presenter connects.
final class XeniOSSurfaceView: UIView {
    private let videoLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Texel",
        category: "XeniOS.Video"
    )
    private var lastLoggedSurfaceState: String?

    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureMetalLayer()
        logSurfaceState(event: "init")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMetalLayer()
        logSurfaceState(event: "init(coder:)")
    }

    private func configureMetalLayer() {
        let layer = metalLayer
        if layer.device == nil {
            layer.device = MTLCreateSystemDefaultDevice()
        }
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.presentsWithTransaction = false
        layer.isOpaque = true
        backgroundColor = .black
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
        logSurfaceState(event: "didMoveToWindow")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configureMetalLayer()

        // XeniOS normally sets drawableSize when its native presenter connects.
        // On some UIKit attachment paths that callback is delayed or skipped;
        // never leave CAMetalLayer at 0x0 while the view already has real bounds.
        let layer = metalLayer
        let scale = window?.screen.scale ?? contentScaleFactor
        if layer.drawableSize.width <= 0 || layer.drawableSize.height <= 0,
           bounds.width > 0, bounds.height > 0 {
            layer.contentsScale = max(scale, 1)
            layer.drawableSize = CGSize(
                width: bounds.width * layer.contentsScale,
                height: bounds.height * layer.contentsScale
            )
        }

        logSurfaceState(event: "layoutSubviews")
    }

    /// Emits only when the drawable-relevant state changes, avoiding per-frame log spam.
    private func logSurfaceState(event: String) {
        let layer = metalLayer
        let deviceName = layer.device?.name ?? "nil"
        let state = [
            "device=\(deviceName)",
            "pixelFormat=\(layer.pixelFormat.rawValue)",
            "bounds=\(NSCoder.string(for: bounds))",
            "drawableSize=\(NSCoder.string(for: layer.drawableSize))",
            "scale=\(contentScaleFactor)",
            "window=\(window == nil ? "nil" : "attached")",
            "hidden=\(isHidden)",
            "alpha=\(alpha)"
        ].joined(separator: " ")
        guard state != lastLoggedSurfaceState else { return }
        lastLoggedSurfaceState = state
        videoLogger.notice("\(event, privacy: .public): \(state, privacy: .public)")
    }
}

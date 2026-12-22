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
        // Reassert only static layer properties. Never change drawableSize:
        // MetalPresenter configures it to match the active guest render target.
        configureMetalLayer()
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

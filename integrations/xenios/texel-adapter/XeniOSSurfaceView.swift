import Metal
import UIKit

/// Texel-owned UIView backed by CAMetalLayer.
/// XeniOS' Metal presenter owns the drawable size and updates it for the guest
/// render target. This view only guarantees that the layer has a usable Metal
/// device and pixel format before the presenter connects.
final class XeniOSSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureMetalLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMetalLayer()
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
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Reassert only static layer properties. Never change drawableSize:
        // MetalPresenter configures it to match the active guest render target.
        configureMetalLayer()
    }
}

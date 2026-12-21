import Metal
import UIKit

/// Texel-owned UIView backed by CAMetalLayer.
/// XeniOS' Metal presenter remains the authority for the guest drawable size.
/// This view only guarantees a valid Metal device/layer before the presenter
/// connects, and supplies a drawable-size fallback during initial UIKit layout.
final class XeniOSSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureMetalLayerIfNeeded()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureMetalLayerIfNeeded()
    }

    private func configureMetalLayerIfNeeded() {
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
        configureMetalLayerIfNeeded()

        // Seed a drawable only when XeniOS' presenter has not configured one
        // yet. Once connected, never overwrite its guest render-target size.
        if metalLayer.drawableSize.width <= 0 || metalLayer.drawableSize.height <= 0 {
            let scale = window?.screen.nativeScale ?? contentScaleFactor
            metalLayer.contentsScale = max(scale, 1)
            metalLayer.drawableSize = CGSize(
                width: max(bounds.width * max(scale, 1), 1),
                height: max(bounds.height * max(scale, 1), 1)
            )
        }
    }
}

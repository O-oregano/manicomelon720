import Metal
import UIKit

/// Texel-owned presentation surface for the XeniOS native iOS window adapter.
/// XeniOS receives this UIView and its CAMetalLayer; UIKit ownership stays in Texel.
final class XeniOSSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let window, bounds.width > 0, bounds.height > 0 else { return }

        let scale = window.screen.scale
        let pixels = CGSize(
            width: (bounds.width * scale).rounded(),
            height: (bounds.height * scale).rounded()
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        if metalLayer.pixelFormat != .bgra8Unorm {
            metalLayer.pixelFormat = .bgra8Unorm
        }
        if metalLayer.drawableSize != pixels {
            metalLayer.drawableSize = pixels
        }
        CATransaction.commit()
    }
}

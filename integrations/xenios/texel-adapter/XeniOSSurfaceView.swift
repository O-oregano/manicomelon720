import UIKit

/// Texel-owned UIView backed by CAMetalLayer.
/// XeniOS' iOS Metal presenter owns the layer's device, pixel format and drawable size.
/// Do not overwrite drawableSize from UIKit layout: the presenter sizes it for the
/// guest render target and updates it when the display/aspect changes.
final class XeniOSSurfaceView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Intentionally leave CAMetalLayer configuration to
        // xe::ui::metal::MetalPresenter::ConnectOrReconnectPaintingToSurfaceFromUIThread.
    }
}

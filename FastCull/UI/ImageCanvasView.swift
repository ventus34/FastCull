import AppKit
import QuartzCore
import SwiftUI

struct ImageCanvasView: NSViewRepresentable {
    let image: LoadedImage?
    let imageIdentity: URL?
    let isZoomed: Bool
    let onToggleZoom: () -> Void

    func makeNSView(context: Context) -> ImageCanvasNSView {
        let view = ImageCanvasNSView()
        view.onToggleZoom = onToggleZoom
        return view
    }

    func updateNSView(_ nsView: ImageCanvasNSView, context: Context) {
        nsView.onToggleZoom = onToggleZoom
        nsView.configure(image: image, identity: imageIdentity, isZoomed: isZoomed)
    }
}

final class ImageCanvasNSView: NSView {
    var onToggleZoom: (() -> Void)?

    private let imageLayer = CALayer()
    private var currentImage: LoadedImage?
    private var currentIdentity: URL?
    private var isZoomed: Bool = false
    private var panOffset: CGPoint = .zero
    private var lastDragPoint: CGPoint?
    private var isDragging: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayer()
    }

    private func setupLayer() {
        wantsLayer = true
        clipsToBounds = true

        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor(srgbRed: 26.0 / 255.0, green: 26.0 / 255.0, blue: 26.0 / 255.0, alpha: 1.0).cgColor
        rootLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull()
        ]
        self.layer = rootLayer

        imageLayer.magnificationFilter = .trilinear
        imageLayer.minificationFilter = .trilinear
        imageLayer.contentsGravity = .resize
        imageLayer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "contents": NSNull(),
            "contentsScale": NSNull(),
            "hidden": NSNull(),
            "opacity": NSNull()
        ]
        rootLayer.addSublayer(imageLayer)
    }

    func configure(image: LoadedImage?, identity: URL?, isZoomed: Bool) {
        let identityChanged = currentIdentity != identity
        let zoomChanged = self.isZoomed != isZoomed
        let imageChanged = currentImage?.cgImage !== image?.cgImage

        currentImage = image
        currentIdentity = identity
        self.isZoomed = isZoomed

        if identityChanged || !isZoomed {
            panOffset = .zero
        }

        if identityChanged || zoomChanged || imageChanged {
            updateImageLayer(updateContents: imageChanged, cgImage: image?.cgImage)
            window?.invalidateCursorRects(for: self)
        }
    }

    override func layout() {
        super.layout()
        updateImageLayer(updateContents: false, cgImage: nil)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateImageLayer(updateContents: false, cgImage: nil)
    }

    override func resetCursorRects() {
        discardCursorRects()
        guard isZoomed, currentImage != nil else { return }
        let cursor: NSCursor = isDragging ? .closedHand : .openHand
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            if !isZoomed, let image = currentImage {
                let clickInView = convert(event.locationInWindow, from: nil)
                panOffset = initialPanOffset(forClickAt: clickInView, image: image)
            }
            onToggleZoom?()
            return
        }

        guard isZoomed, currentImage != nil else {
            super.mouseDown(with: event)
            return
        }

        isDragging = true
        lastDragPoint = convert(event.locationInWindow, from: nil)
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isZoomed, isDragging, let previous = lastDragPoint else {
            super.mouseDragged(with: event)
            return
        }

        let current = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: current.x - previous.x, y: current.y - previous.y)
        lastDragPoint = current

        panOffset.x += delta.x
        panOffset.y += delta.y
        updateImageLayer(updateContents: false, cgImage: nil)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            isDragging = false
            lastDragPoint = nil
            window?.invalidateCursorRects(for: self)
            if isZoomed {
                NSCursor.openHand.set()
            }
        }
        super.mouseUp(with: event)
    }

    private func currentBackingScale() -> CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func actualDisplaySize(for image: LoadedImage, backingScale: CGFloat) -> CGSize {
        CGSize(
            width: CGFloat(image.pixelWidth) / backingScale,
            height: CGFloat(image.pixelHeight) / backingScale
        )
    }

    private func initialPanOffset(forClickAt point: CGPoint, image: LoadedImage) -> CGPoint {
        let viewBounds = bounds
        guard viewBounds.width > 0, viewBounds.height > 0 else { return .zero }

        let backingScale = currentBackingScale()
        let actualSize = actualDisplaySize(for: image, backingScale: backingScale)
        let fitScale = min(viewBounds.width / actualSize.width, viewBounds.height / actualSize.height, 1.0)
        guard fitScale > 0 else { return .zero }

        let dxFromCenter = point.x - viewBounds.midX
        let dyFromCenter = point.y - viewBounds.midY
        let zoomFactor = 1.0 / fitScale
        return CGPoint(
            x: -dxFromCenter * (zoomFactor - 1.0),
            y: -dyFromCenter * (zoomFactor - 1.0)
        )
    }

    private func updateImageLayer(updateContents: Bool, cgImage: CGImage?) {
        let viewBounds = bounds
        guard let image = currentImage, viewBounds.width > 0, viewBounds.height > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setAnimationDuration(0)
            if updateContents {
                imageLayer.contents = cgImage
            }
            imageLayer.isHidden = true
            CATransaction.commit()
            return
        }

        let backingScale = currentBackingScale()
        let actualSize = actualDisplaySize(for: image, backingScale: backingScale)

        let drawSize: CGSize
        if isZoomed {
            drawSize = actualSize
            let maxPanX = max(0, (drawSize.width - viewBounds.width) / 2.0)
            let maxPanY = max(0, (drawSize.height - viewBounds.height) / 2.0)
            panOffset.x = min(max(panOffset.x, -maxPanX), maxPanX)
            panOffset.y = min(max(panOffset.y, -maxPanY), maxPanY)
        } else {
            let scale = min(viewBounds.width / actualSize.width, viewBounds.height / actualSize.height, 1.0)
            drawSize = CGSize(width: actualSize.width * scale, height: actualSize.height * scale)
            panOffset = .zero
        }

        let rawX = viewBounds.midX - drawSize.width / 2.0 + panOffset.x
        let rawY = viewBounds.midY - drawSize.height / 2.0 + panOffset.y

        let alignedFrame = CGRect(
            x: (rawX * backingScale).rounded() / backingScale,
            y: (rawY * backingScale).rounded() / backingScale,
            width: (drawSize.width * backingScale).rounded() / backingScale,
            height: (drawSize.height * backingScale).rounded() / backingScale
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setAnimationDuration(0)
        if updateContents {
            imageLayer.contents = cgImage
        }
        imageLayer.isHidden = false
        imageLayer.contentsScale = backingScale
        imageLayer.frame = alignedFrame
        CATransaction.commit()
    }
}

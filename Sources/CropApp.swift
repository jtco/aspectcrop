import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO
import CoreImage

// MARK: - Aspect Ratio Presets

struct AspectRatio: Identifiable, Hashable {
    let id = UUID()
    let name: String
    // width/height ratio. nil == free-form (no constraint)
    let ratio: CGFloat?

    static let presets: [AspectRatio] = [
        AspectRatio(name: "Free", ratio: nil),
        AspectRatio(name: "1:1", ratio: 1.0 / 1.0),
        AspectRatio(name: "16:9", ratio: 16.0 / 9.0),
        AspectRatio(name: "9:16", ratio: 9.0 / 16.0),
        AspectRatio(name: "4:3", ratio: 4.0 / 3.0),
        AspectRatio(name: "3:4", ratio: 3.0 / 4.0),
        AspectRatio(name: "3:2", ratio: 3.0 / 2.0),
        AspectRatio(name: "2:3", ratio: 2.0 / 3.0),
        AspectRatio(name: "5:4", ratio: 5.0 / 4.0),
        AspectRatio(name: "4:5", ratio: 4.0 / 5.0),
    ]

    static func == (lhs: AspectRatio, rhs: AspectRatio) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Loaded Image Model

/// Holds the original, full-resolution source image and its file metadata.
/// The original is never mutated — edits (crop/resize) produce a new
/// `workingImage` in `AppState` so the user can always reset back to source.
final class LoadedImage {
    let url: URL
    /// Pixel data with EXIF orientation already baked in (upright, as the
    /// photo actually looks) — see `CGImage.applyingEXIFOrientation`.
    let cgImage: CGImage
    let pixelWidth: CGFloat
    let pixelHeight: CGFloat
    /// Preferred output UTType, derived from the source file.
    let sourceType: UTType

    init?(url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }
        self.url = url

        // Cameras (especially phones) commonly store portrait photos as
        // landscape pixel buffers plus an EXIF orientation tag. Reading pixels
        // without applying that tag silently rotates/mirrors the photo, so we
        // normalize orientation once at load time and work in upright pixels
        // from then on — crop/resize/rotate all operate on true "what you see".
        var orientation: CGImagePropertyOrientation = .up
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let raw = props[kCGImagePropertyOrientation] as? UInt32,
           let parsed = CGImagePropertyOrientation(rawValue: raw) {
            orientation = parsed
        }
        self.cgImage = raw.applyingEXIFOrientation(orientation) ?? raw

        self.pixelWidth = CGFloat(cgImage.width)
        self.pixelHeight = CGFloat(cgImage.height)

        if let typeID = CGImageSourceGetType(src) as String?,
           let ut = UTType(typeID) {
            self.sourceType = ut
        } else {
            self.sourceType = .png
        }
    }
}

// MARK: - Orientation / Rotate / Flip

extension CGImage {
    /// Bakes the given EXIF orientation into the pixel buffer, returning an
    /// upright image. No-ops (returns self) for `.up`.
    func applyingEXIFOrientation(_ orientation: CGImagePropertyOrientation) -> CGImage? {
        if orientation == .up { return self }

        let ciImage = CIImage(cgImage: self).oriented(orientation)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(ciImage, from: ciImage.extent)
    }
}

enum RotationDirection {
    case clockwise90
    case counterclockwise90
    case flipHorizontal
    case flipVertical
}

enum ImageTransformer {
    /// Rotates/flips a CGImage losslessly (pixel-exact permutation, no resampling).
    static func transform(_ image: CGImage, _ direction: RotationDirection) -> CGImage? {
        let w = image.width
        let h = image.height

        switch direction {
        case .clockwise90, .counterclockwise90:
            guard let ctx = CGContext(
                data: nil, width: h, height: w,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.translateBy(x: CGFloat(h) / 2, y: CGFloat(w) / 2)
            let angle: CGFloat = direction == .clockwise90 ? -.pi / 2 : .pi / 2
            ctx.rotate(by: angle)
            ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()

        case .flipHorizontal, .flipVertical:
            guard let ctx = CGContext(
                data: nil, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            if direction == .flipHorizontal {
                ctx.translateBy(x: CGFloat(w), y: 0)
                ctx.scaleBy(x: -1, y: 1)
            } else {
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: 1, y: -1)
            }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage()
        }
    }
}

// MARK: - High-Quality Resize

enum ImageResizer {
    /// Resizes a CGImage using Lanczos resampling (Core Image), the standard
    /// high-quality algorithm for both up- and down-scaling — sharper than
    /// plain bilinear/CGContext interpolation, especially when shrinking.
    static func resize(_ image: CGImage, to targetSize: CGSize) -> CGImage? {
        let w = max(1, Int(targetSize.width.rounded()))
        let h = max(1, Int(targetSize.height.rounded()))
        if w == image.width && h == image.height { return image }

        let ciImage = CIImage(cgImage: image)
        let scaleX = CGFloat(w) / CGFloat(image.width)
        let scaleY = CGFloat(h) / CGFloat(image.height)

        guard let lanczos = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        lanczos.setValue(ciImage, forKey: kCIInputImageKey)
        // CILanczosScaleTransform applies inputScale on X and
        // (inputScale * inputAspectRatio) on Y, so derive aspectRatio = Y/X.
        lanczos.setValue(scaleX, forKey: kCIInputScaleKey)
        lanczos.setValue(scaleY / scaleX, forKey: kCIInputAspectRatioKey)
        guard let output = lanczos.outputImage else { return nil }

        let targetRect = CGRect(x: 0, y: 0, width: w, height: h)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(output, from: targetRect)
    }
}

// MARK: - App State

final class AppState: ObservableObject {
    // Shared instance so file-open events from Finder can route into the UI.
    static let shared = AppState()

    @Published var loaded: LoadedImage?
    /// The current edit result: original until Crop/Resize is applied, then
    /// replaced by the edited pixels. Both crop and resize read/write this,
    /// so either operation can run before or after the other.
    @Published var workingImage: CGImage?
    @Published var selectedRatio: AspectRatio = AspectRatio.presets[0]
    // Crop rect in IMAGE PIXEL coordinates, origin top-left, relative to workingImage.
    @Published var cropRect: CGRect = .zero
    @Published var statusMessage: String = "Open an image to begin (⌘O)"

    // Resize panel state
    @Published var showResizePanel: Bool = false
    @Published var resizeWidth: Int = 0
    @Published var resizeHeight: Int = 0
    @Published var resizeLockAspect: Bool = true

    var workingWidth: CGFloat { CGFloat(workingImage?.width ?? 0) }
    var workingHeight: CGFloat { CGFloat(workingImage?.height ?? 0) }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .bmp, .gif, .heic, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            load(url: url)
        }
    }

    func load(url: URL) {
        guard let img = LoadedImage(url: url) else {
            statusMessage = "Could not load image: \(url.lastPathComponent)"
            return
        }
        loaded = img
        workingImage = img.cgImage
        resetCropToFull()
        applyRatio(selectedRatio, recenter: true)
        syncResizeFieldsToWorkingImage()
        statusMessage = "\(url.lastPathComponent) — \(Int(img.pixelWidth))×\(Int(img.pixelHeight)) px"
    }

    /// Discards all edits and restores the working image to the original source pixels.
    func resetToOriginal() {
        guard let img = loaded else { return }
        workingImage = img.cgImage
        resetCropToFull()
        applyRatio(selectedRatio, recenter: true)
        syncResizeFieldsToWorkingImage()
        statusMessage = "Reset to original — \(Int(img.pixelWidth))×\(Int(img.pixelHeight)) px"
    }

    private func resetCropToFull() {
        cropRect = CGRect(x: 0, y: 0, width: workingWidth, height: workingHeight)
    }

    /// Resize the crop rect to match the target aspect ratio, keeping it as
    /// large as possible while centered within the image (or the current rect).
    func applyRatio(_ ratio: AspectRatio, recenter: Bool) {
        selectedRatio = ratio
        guard workingImage != nil else { return }
        guard let r = ratio.ratio else { return } // Free: leave rect as-is.

        let iw = workingWidth
        let ih = workingHeight

        // Largest rect of the given ratio that fits inside the image.
        var w = iw
        var h = w / r
        if h > ih {
            h = ih
            w = h * r
        }

        let cx: CGFloat
        let cy: CGFloat
        if recenter || cropRect == .zero {
            cx = iw / 2
            cy = ih / 2
        } else {
            cx = cropRect.midX
            cy = cropRect.midY
        }

        var x = cx - w / 2
        var y = cy - h / 2
        // Clamp inside the image.
        x = min(max(0, x), iw - w)
        y = min(max(0, y), ih - h)
        cropRect = CGRect(x: x, y: y, width: w, height: h)
    }

    /// Bakes the current crop rect into the working image. After this, the
    /// crop rect resets to the (now smaller) full frame, so Save writes the
    /// cropped result and a further Resize operates on the cropped pixels.
    func applyCrop() {
        guard let current = workingImage else { return }
        let rect = cropRect.integral
        guard rect.width >= 1, rect.height >= 1 else {
            statusMessage = "Crop area is too small."
            return
        }
        guard rect != CGRect(x: 0, y: 0, width: workingWidth, height: workingHeight) else {
            statusMessage = "Crop already matches the full image — nothing to apply."
            return
        }
        guard let cropped = current.cropping(to: rect) else {
            statusMessage = "Crop failed."
            return
        }
        workingImage = cropped
        resetCropToFull()
        syncResizeFieldsToWorkingImage()
        statusMessage = "Crop applied — \(cropped.width)×\(cropped.height) px"
    }

    func syncResizeFieldsToWorkingImage() {
        resizeWidth = Int(workingWidth)
        resizeHeight = Int(workingHeight)
    }

    /// Updates the resize width field, cascading to height if aspect is locked.
    func setResizeWidth(_ newWidth: Int) {
        let newWidth = max(1, newWidth)
        if resizeLockAspect, workingWidth > 0 {
            let ratio = workingHeight / workingWidth
            resizeHeight = max(1, Int((CGFloat(newWidth) * ratio).rounded()))
        }
        resizeWidth = newWidth
    }

    /// Updates the resize height field, cascading to width if aspect is locked.
    func setResizeHeight(_ newHeight: Int) {
        let newHeight = max(1, newHeight)
        if resizeLockAspect, workingHeight > 0 {
            let ratio = workingWidth / workingHeight
            resizeWidth = max(1, Int((CGFloat(newHeight) * ratio).rounded()))
        }
        resizeHeight = newHeight
    }

    /// Scales resize fields by a percentage of the current working image size.
    func setResizePercent(_ percent: CGFloat) {
        resizeWidth = max(1, Int((workingWidth * percent).rounded()))
        resizeHeight = max(1, Int((workingHeight * percent).rounded()))
    }

    /// Bakes the resize into the working image using high-quality Lanczos
    /// resampling. Runs on whatever the working image currently is — so it
    /// composes with crop regardless of which was applied first.
    func applyResize() {
        guard let current = workingImage else { return }
        guard resizeWidth >= 1, resizeHeight >= 1 else {
            statusMessage = "Enter a valid size."
            return
        }
        let target = CGSize(width: resizeWidth, height: resizeHeight)
        guard let resized = ImageResizer.resize(current, to: target) else {
            statusMessage = "Resize failed."
            return
        }
        workingImage = resized
        resetCropToFull()
        applyRatio(selectedRatio, recenter: true)
        syncResizeFieldsToWorkingImage()
        showResizePanel = false
        statusMessage = "Resized — \(resized.width)×\(resized.height) px"
    }

    /// Rotates or flips the working image losslessly. Resets the crop rect to
    /// the full (now possibly reshaped) frame since old coordinates no longer
    /// line up after a 90° turn.
    func applyTransform(_ direction: RotationDirection) {
        guard let current = workingImage else { return }
        guard let transformed = ImageTransformer.transform(current, direction) else {
            statusMessage = "Transform failed."
            return
        }
        workingImage = transformed
        resetCropToFull()
        applyRatio(selectedRatio, recenter: true)
        syncResizeFieldsToWorkingImage()
        statusMessage = "\(transformed.width)×\(transformed.height) px"
    }

    func saveCrop() {
        guard let img = loaded, let working = workingImage else { return }

        // If there's a pending (un-applied) crop selection smaller than the
        // full working image, bake it in first so Save always reflects what's
        // shown on screen.
        let rect = cropRect.integral
        var toSave = working
        if rect.width >= 1, rect.height >= 1,
           rect != CGRect(x: 0, y: 0, width: workingWidth, height: workingHeight),
           let cropped = working.cropping(to: rect) {
            toSave = cropped
        }

        let panel = NSSavePanel()
        let outType = img.sourceType
        panel.allowedContentTypes = [outType]
        let baseName = img.url.deletingPathExtension().lastPathComponent
        let ext = outType.preferredFilenameExtension ?? img.url.pathExtension
        panel.nameFieldStringValue = "\(baseName)-cropped.\(ext)"
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let outURL = panel.url else { return }

        if writeImage(toSave, to: outURL, type: outType, source: img) {
            statusMessage = "Saved \(outURL.lastPathComponent) — \(toSave.width)×\(toSave.height) px"
        } else {
            statusMessage = "Failed to save image."
        }
    }

    /// Write the cropped CGImage losslessly (PNG/TIFF) or at maximum quality (JPEG/HEIC).
    private func writeImage(_ image: CGImage, to url: URL, type: UTType, source: LoadedImage) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return false
        }

        var props: [CFString: Any] = [:]
        // For lossy formats, force maximum quality (1.0). For PNG/TIFF this is ignored (lossless).
        props[kCGImageDestinationLossyCompressionQuality] = 1.0

        // Preserve orientation / DPI metadata from the source where available.
        if let srcRef = CGImageSourceCreateWithURL(source.url as CFURL, nil),
           let srcProps = CGImageSourceCopyPropertiesAtIndex(srcRef, 0, nil) as? [CFString: Any] {
            if let dpiW = srcProps[kCGImagePropertyDPIWidth] { props[kCGImagePropertyDPIWidth] = dpiW }
            if let dpiH = srcProps[kCGImagePropertyDPIHeight] { props[kCGImagePropertyDPIHeight] = dpiH }
        }

        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

// MARK: - Crop Overlay View

/// Draws the image and an interactive crop rectangle. All interaction math is
/// done in view coordinates then converted back to image-pixel coordinates.
struct CropCanvas: View {
    @ObservedObject var state: AppState

    // Drag session state
    @State private var dragStartRect: CGRect? = nil
    @State private var activeHandle: Handle? = nil

    enum Handle {
        case body
        case topLeft, topRight, bottomLeft, bottomRight
    }

    var body: some View {
        GeometryReader { geo in
            if let cg = state.workingImage {
                let imgW = CGFloat(cg.width)
                let imgH = CGFloat(cg.height)
                let layout = fittedLayout(imageW: imgW, imageH: imgH, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: layout.size.width, height: layout.size.height)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)

                    // Crop rectangle in view coordinates
                    let vr = imageRectToView(state.cropRect, layout: layout)

                    // Dimmed outside area
                    DimMask(cropRect: vr, canvasSize: geo.size)
                        .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)

                    // Crop border + grid
                    CropBorder(rect: vr)
                        .allowsHitTesting(false)

                    // Corner handles
                    ForEach(cornerHandles(vr), id: \.0) { pair in
                        HandleDot()
                            .position(pair.1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(dragGesture(layout: layout, canvas: geo.size))
            } else {
                DropPrompt(state: state)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    // MARK: Layout helpers

    struct Layout {
        var size: CGSize      // displayed image size (aspect-fit)
        var origin: CGPoint   // top-left of image within canvas
        var scale: CGFloat    // displayed / pixel
    }

    private func fittedLayout(imageW: CGFloat, imageH: CGFloat, in canvas: CGSize) -> Layout {
        let scale = min(canvas.width / imageW, canvas.height / imageH)
        let size = CGSize(width: imageW * scale, height: imageH * scale)
        let origin = CGPoint(x: (canvas.width - size.width) / 2,
                             y: (canvas.height - size.height) / 2)
        return Layout(size: size, origin: origin, scale: scale)
    }

    private func imageRectToView(_ r: CGRect, layout: Layout) -> CGRect {
        CGRect(x: layout.origin.x + r.origin.x * layout.scale,
               y: layout.origin.y + r.origin.y * layout.scale,
               width: r.width * layout.scale,
               height: r.height * layout.scale)
    }

    private func viewPointToImage(_ p: CGPoint, layout: Layout) -> CGPoint {
        CGPoint(x: (p.x - layout.origin.x) / layout.scale,
                y: (p.y - layout.origin.y) / layout.scale)
    }

    private func cornerHandles(_ r: CGRect) -> [(String, CGPoint)] {
        [("tl", CGPoint(x: r.minX, y: r.minY)),
         ("tr", CGPoint(x: r.maxX, y: r.minY)),
         ("bl", CGPoint(x: r.minX, y: r.maxY)),
         ("br", CGPoint(x: r.maxX, y: r.maxY))]
    }

    // MARK: Gesture

    private func dragGesture(layout: Layout, canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard state.workingImage != nil else { return }
                let vr = imageRectToView(state.cropRect, layout: layout)

                if activeHandle == nil {
                    activeHandle = hitTest(value.startLocation, in: vr)
                    dragStartRect = state.cropRect
                }
                guard let handle = activeHandle, let startRect = dragStartRect else { return }

                let dxImg = value.translation.width / layout.scale
                let dyImg = value.translation.height / layout.scale
                updateCrop(handle: handle, startRect: startRect, dx: dxImg, dy: dyImg)
            }
            .onEnded { _ in
                activeHandle = nil
                dragStartRect = nil
            }
    }

    private func hitTest(_ p: CGPoint, in vr: CGRect) -> Handle {
        let t: CGFloat = 24 // hit slop in points
        func near(_ a: CGPoint) -> Bool { abs(p.x - a.x) <= t && abs(p.y - a.y) <= t }
        if near(CGPoint(x: vr.minX, y: vr.minY)) { return .topLeft }
        if near(CGPoint(x: vr.maxX, y: vr.minY)) { return .topRight }
        if near(CGPoint(x: vr.minX, y: vr.maxY)) { return .bottomLeft }
        if near(CGPoint(x: vr.maxX, y: vr.maxY)) { return .bottomRight }
        return .body
    }

    /// Update crop rect (image pixel space) for the given handle drag.
    private func updateCrop(handle: Handle, startRect: CGRect, dx: CGFloat, dy: CGFloat) {
        guard state.workingImage != nil else { return }
        let iw = state.workingWidth
        let ih = state.workingHeight
        let ratio = state.selectedRatio.ratio

        if handle == .body {
            var x = startRect.origin.x + dx
            var y = startRect.origin.y + dy
            x = min(max(0, x), iw - startRect.width)
            y = min(max(0, y), ih - startRect.height)
            state.cropRect = CGRect(x: x, y: y, width: startRect.width, height: startRect.height)
            return
        }

        // Corner resize. Anchor is the opposite corner.
        let anchor: CGPoint
        switch handle {
        case .topLeft:     anchor = CGPoint(x: startRect.maxX, y: startRect.maxY)
        case .topRight:    anchor = CGPoint(x: startRect.minX, y: startRect.maxY)
        case .bottomLeft:  anchor = CGPoint(x: startRect.maxX, y: startRect.minY)
        case .bottomRight: anchor = CGPoint(x: startRect.minX, y: startRect.minY)
        case .body:        return
        }

        // Current dragged corner position.
        var corner: CGPoint
        switch handle {
        case .topLeft:     corner = CGPoint(x: startRect.minX + dx, y: startRect.minY + dy)
        case .topRight:    corner = CGPoint(x: startRect.maxX + dx, y: startRect.minY + dy)
        case .bottomLeft:  corner = CGPoint(x: startRect.minX + dx, y: startRect.maxY + dy)
        case .bottomRight: corner = CGPoint(x: startRect.maxX + dx, y: startRect.maxY + dy)
        case .body:        return
        }

        corner.x = min(max(0, corner.x), iw)
        corner.y = min(max(0, corner.y), ih)

        var w = abs(corner.x - anchor.x)
        var h = abs(corner.y - anchor.y)

        let minSize: CGFloat = 10
        if let r = ratio {
            // Constrain to aspect ratio. Use the dominant drag axis.
            if w / max(h, 0.001) > r {
                h = w / r
            } else {
                w = h * r
            }
            // Re-clamp so the ratio'd rect stays within image from the anchor.
            let maxW: CGFloat
            let maxH: CGFloat
            switch handle {
            case .topLeft:     maxW = anchor.x;          maxH = anchor.y
            case .topRight:    maxW = iw - anchor.x;     maxH = anchor.y
            case .bottomLeft:  maxW = anchor.x;          maxH = ih - anchor.y
            case .bottomRight: maxW = iw - anchor.x;     maxH = ih - anchor.y
            case .body:        maxW = iw; maxH = ih
            }
            if w > maxW { w = maxW; h = w / r }
            if h > maxH { h = maxH; w = h * r }
        }

        w = max(minSize, w)
        h = max(minSize, h)

        // Rebuild rect anchored at the opposite corner.
        let newX: CGFloat
        let newY: CGFloat
        switch handle {
        case .topLeft:     newX = anchor.x - w; newY = anchor.y - h
        case .topRight:    newX = anchor.x;     newY = anchor.y - h
        case .bottomLeft:  newX = anchor.x - w; newY = anchor.y
        case .bottomRight: newX = anchor.x;     newY = anchor.y
        case .body:        newX = startRect.origin.x; newY = startRect.origin.y
        }

        var rect = CGRect(x: newX, y: newY, width: w, height: h)
        // Final clamp inside image bounds.
        if rect.minX < 0 { rect.origin.x = 0 }
        if rect.minY < 0 { rect.origin.y = 0 }
        if rect.maxX > iw { rect.origin.x = iw - rect.width }
        if rect.maxY > ih { rect.origin.y = ih - rect.height }
        state.cropRect = rect
    }
}

// MARK: - Sub-views

/// Even-odd mask: full canvas minus the crop rect (so the outside dims).
struct DimMask: Shape {
    let cropRect: CGRect
    let canvasSize: CGSize
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addRect(CGRect(origin: .zero, size: canvasSize))
        p.addRect(cropRect)
        return p
    }
}

/// The crop frame outline plus a rule-of-thirds grid, drawn in view coordinates.
struct CropBorder: View {
    let rect: CGRect

    var body: some View {
        ZStack {
            // Thin grid lines
            Path { p in
                for i in 1...2 {
                    let x = rect.minX + rect.width * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: rect.minY))
                    p.addLine(to: CGPoint(x: x, y: rect.maxY))
                    let y = rect.minY + rect.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: rect.minX, y: y))
                    p.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.4), lineWidth: 0.75)

            // Frame border
            Path { p in p.addRect(rect) }
                .stroke(Color.white, lineWidth: 1.5)
        }
    }
}

struct HandleDot: View {
    var body: some View {
        Circle()
            .fill(Color.white)
            .frame(width: 12, height: 12)
            .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
            .shadow(radius: 1)
    }
}

struct DropPrompt: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56, weight: .light))
                .foregroundColor(.secondary)
            Text("Drop an image here")
                .font(.title2)
            Text("or press ⌘O to open")
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url = url {
                DispatchQueue.main.async { state.load(url: url) }
            }
        }
        return true
    }
}

// MARK: - Main Content

struct ContentView: View {
    @StateObject var state = AppState.shared

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            HStack(spacing: 8) {
                openGroup
                Divider().frame(height: 20)
                aspectGroup
                Divider().frame(height: 20)
                transformGroup
                Divider().frame(height: 20)
                editGroup
                Spacer()
                saveButton
            }
            .padding(10)
            .background(.bar)

            Divider()

            CropCanvas(state: state)
                .frame(minWidth: 600, minHeight: 400)
                .background(Color(nsColor: .windowBackgroundColor))
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    guard let provider = providers.first else { return false }
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url = url {
                            DispatchQueue.main.async { state.load(url: url) }
                        }
                    }
                    return true
                }

            Divider()

            // Status bar
            HStack {
                Text(state.statusMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                if state.loaded != nil {
                    Text("Image: \(Int(state.workingWidth))×\(Int(state.workingHeight)) px   Crop: \(Int(state.cropRect.width))×\(Int(state.cropRect.height)) px")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .frame(minWidth: 760, minHeight: 520)
        // Images opened from Finder (double-click / drag-onto-icon) arrive here.
        .onOpenURL { url in
            state.load(url: url)
        }
    }

    // MARK: Toolbar groups

    private var openGroup: some View {
        Button {
            state.openPanel()
        } label: {
            Label("Open", systemImage: "folder")
        }
        .keyboardShortcut("o", modifiers: .command)
    }

    private var aspectGroup: some View {
        HStack(spacing: 8) {
            Text("Aspect:")
                .foregroundColor(.secondary)

            Picker("", selection: Binding(
                get: { state.selectedRatio },
                set: { state.applyRatio($0, recenter: true) }
            )) {
                ForEach(AspectRatio.presets) { preset in
                    Text(preset.name).tag(preset)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 110)

            Button {
                state.applyCrop()
            } label: {
                Label("Apply Crop", systemImage: "crop")
            }
        }
        .disabled(state.loaded == nil)
    }

    private var transformGroup: some View {
        HStack(spacing: 2) {
            Button {
                state.applyTransform(.counterclockwise90)
            } label: {
                Image(systemName: "rotate.left")
            }
            .help("Rotate left 90°")

            Button {
                state.applyTransform(.clockwise90)
            } label: {
                Image(systemName: "rotate.right")
            }
            .help("Rotate right 90°")

            Button {
                state.applyTransform(.flipHorizontal)
            } label: {
                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            }
            .help("Flip horizontal")

            Button {
                state.applyTransform(.flipVertical)
            } label: {
                Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
            }
            .help("Flip vertical")
        }
        .disabled(state.loaded == nil)
    }

    private var editGroup: some View {
        HStack(spacing: 8) {
            Button {
                state.syncResizeFieldsToWorkingImage()
                state.showResizePanel = true
            } label: {
                Label("Resize…", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .popover(isPresented: $state.showResizePanel, arrowEdge: .bottom) {
                ResizePanel(state: state)
            }

            Button {
                state.resetToOriginal()
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
            }
        }
        .disabled(state.loaded == nil)
    }

    private var saveButton: some View {
        Button {
            state.saveCrop()
        } label: {
            Label("Save…", systemImage: "square.and.arrow.down")
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(state.loaded == nil)
        .buttonStyle(.borderedProminent)
    }
}

// MARK: - Resize Panel

struct ResizePanel: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Resize Image")
                .font(.headline)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Width").font(.caption).foregroundColor(.secondary)
                    TextField("Width", value: Binding(
                        get: { state.resizeWidth },
                        set: { state.setResizeWidth($0) }
                    ), formatter: Self.intFormatter)
                    .frame(width: 90)
                    .textFieldStyle(.roundedBorder)
                }

                Image(systemName: "xmark")
                    .foregroundColor(.secondary)
                    .padding(.top, 14)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Height").font(.caption).foregroundColor(.secondary)
                    TextField("Height", value: Binding(
                        get: { state.resizeHeight },
                        set: { state.setResizeHeight($0) }
                    ), formatter: Self.intFormatter)
                    .frame(width: 90)
                    .textFieldStyle(.roundedBorder)
                }

                Button {
                    state.resizeLockAspect.toggle()
                } label: {
                    Image(systemName: state.resizeLockAspect ? "lock.fill" : "lock.open.fill")
                }
                .buttonStyle(.borderless)
                .help(state.resizeLockAspect ? "Aspect ratio locked — click to unlock" : "Aspect ratio unlocked — click to lock")
                .padding(.top, 14)
            }

            HStack(spacing: 6) {
                Text("Quick:").font(.caption).foregroundColor(.secondary)
                ForEach([25, 50, 75, 100], id: \.self) { pct in
                    Button("\(pct)%") {
                        state.setResizePercent(CGFloat(pct) / 100)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            Text("Current: \(Int(state.workingWidth))×\(Int(state.workingHeight)) px")
                .font(.caption)
                .foregroundColor(.secondary)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    state.showResizePanel = false
                }
                Button("Apply") {
                    state.applyResize()
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.resizeWidth < 1 || state.resizeHeight < 1)
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    static let intFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.minimum = 1
        f.maximum = 20000
        return f
    }()
}

// MARK: - App Entry

/// Ensures the app activates and its window is centered on the main screen at
/// launch (a bare swiftc-built SwiftUI app can otherwise restore off-screen).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Position after SwiftUI's own frame-restoration has run, so we win.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            self.placeWindowOnMainScreen()
        }
    }

    private func placeWindowOnMainScreen() {
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) ?? NSApp.windows.first else { return }
        // Disable frame autosave so a bad off-screen frame can't be restored again.
        window.setFrameAutosaveName("")

        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            window.center(); window.makeKeyAndOrderFront(nil); return
        }
        var frame = window.frame
        frame.origin.x = visible.midX - frame.width / 2
        frame.origin.y = visible.midY - frame.height / 2
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    // Handle images opened from Finder (double-click, drag-onto-icon, `open -a`).
    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.first {
            AppState.shared.load(url: url)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct CropApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {} // remove "New"
        }
    }
}

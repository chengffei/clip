import AppKit
import CoreImage
import CoreVideo

/// The outline of a recorded window: 255 inside, 0 in the corners outside it.
///
/// MP4 (H.264) has no transparency, so the outside is painted white there; the
/// GIF export makes it transparent.
struct WindowShapeMask: Sendable {
    let image: CGImage

    /// nil when the image has nothing transparent around its edge.
    init?(windowImage: NSImage) {
        guard let cg = windowImage.cgImagePreservingBacking() else { return nil }
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        let width = cg.width, height = cg.height
        guard let alpha = Self.alphaPlane(of: cg, width: width, height: height),
              let mask = Self.outline(alpha: alpha, width: width, height: height),
              let image = Self.grayImage(mask, width: width, height: height) else { return nil }
        self.image = image
    }

    /// Mask bytes at another size, top row first.
    func coverage(width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }

    private static func alphaPlane(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return (0..<(width * height)).map { rgba[$0 * 4 + 3] }
    }

    /// Flood the transparent area in from the image's edge and keep the real
    /// alpha only there and on the antialiased rim beside it. Translucent
    /// panels and holes inside the window stay fully visible.
    private static func outline(alpha: [UInt8], width: Int, height: Int) -> [UInt8]? {
        var outside = [Bool](repeating: false, count: alpha.count)
        var stack: [Int] = []
        func visit(_ index: Int) {
            if !outside[index], alpha[index] <= 3 {
                outside[index] = true
                stack.append(index)
            }
        }
        for x in 0..<width { visit(x); visit((height - 1) * width + x) }
        for y in 0..<height { visit(y * width); visit(y * width + width - 1) }
        guard !stack.isEmpty else { return nil }

        var mask = [UInt8](repeating: 255, count: alpha.count)
        while let index = stack.popLast() {
            let x = index % width, y = index / width
            mask[index] = 0
            if x > 0 { visit(index - 1) }
            if x < width - 1 { visit(index + 1) }
            if y > 0 { visit(index - width) }
            if y < height - 1 { visit(index + width) }
            for ny in max(0, y - 2)...min(height - 1, y + 2) {
                for nx in max(0, x - 2)...min(width - 1, x + 2) {
                    mask[ny * width + nx] = alpha[ny * width + nx]
                }
            }
        }
        for index in outside.indices where outside[index] { mask[index] = 0 }
        return mask
    }

    private static func grayImage(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

/// Paints everything outside a window's outline white, frame by frame.
/// Writes to a buffer of its own: ScreenCaptureKit may reuse the stream's.
final class WindowShapeFrameRenderer {
    private let context = CIContext(options: [
        .workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false
    ])
    private let mask: CIImage
    private let background: CIImage
    private let bounds: CGRect

    init(shape: WindowShapeMask, width: Int, height: Int) {
        bounds = CGRect(x: 0, y: 0, width: width, height: height)
        mask = CIImage(cgImage: shape.image, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / CGFloat(shape.image.width),
                y: CGFloat(height) / CGFloat(shape.image.height)
            ))
        background = CIImage(color: .white).cropped(to: bounds)
    }

    func render(_ source: CVPixelBuffer, pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var output: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output)
        guard let output else { return nil }
        let frame = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
        let shaped = frame.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask
        ])
        context.render(shaped, to: output, bounds: bounds, colorSpace: nil)
        CVBufferPropagateAttachments(source, output)
        return output
    }
}

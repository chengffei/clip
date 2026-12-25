import CoreGraphics
import Foundation

/// Long screenshots are recognized in overlapping pieces. Shrinking them to
/// the recognizer's input size instead left 28 px text about 4 px tall, and a
/// 13,480 px capture lost 60 % of its lines.
enum TallImagePieces {
    /// Piece height at the recognizer's scale.
    static let pieceHeight = 2000.0
    /// Tall enough for any line of text to be whole in one of two neighbours.
    static let overlap = 240.0

    /// Rows of each piece, top first. One range when the image is read whole,
    /// which is fine down to half size.
    static func ranges(width: Int, height: Int) -> [Range<Int>] {
        guard width > 0, height > 0 else { return [0..<max(height, 0)] }
        let scale = min(1, pieceHeight / Double(width))
        guard Double(height) * scale > pieceHeight * 2 else { return [0..<height] }
        let step = (pieceHeight - overlap) / scale, tall = pieceHeight / scale
        let count = Int((Double(height) - overlap / scale) / step + 0.999)
        return (0..<count).map { index in
            let top = Int(Double(index) * step)
            return top..<(index == count - 1 ? height : min(height, Int(Double(top) + tall)))
        }
    }

    /// Runs `recognize` on every piece and maps the results back to the whole
    /// image. Each line is taken from exactly one piece: the seam inside an
    /// overlap runs through the emptiest rows, and a line belongs to the side
    /// its middle is on.
    static func recognize(
        _ image: CGImage,
        ranges: [Range<Int>],
        with recognize: (CGImage) throws -> [RecognizedTextLine]
    ) throws -> [RecognizedTextLine] {
        let height = CGFloat(image.height)
        var result: [RecognizedTextLine] = []
        var from = 0
        for (index, range) in ranges.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let rect = CGRect(x: 0, y: range.lowerBound, width: image.width, height: range.count)
                guard let piece = image.cropping(to: rect) else { throw PPOCRError.image }
                let to = index + 1 < ranges.count
                    ? seam(in: image, between: ranges[index + 1].lowerBound, and: range.upperBound)
                    : image.height
                /// Vision-normalized (bottom-left origin) in the piece, then in the whole.
                func mapped(_ box: CGRect) -> CGRect {
                    let top = CGFloat(range.lowerBound) + (1 - box.maxY) * CGFloat(range.count)
                    let tall = box.height * CGFloat(range.count)
                    return CGRect(x: box.minX, y: 1 - (top + tall) / height, width: box.width, height: tall / height)
                }
                for line in try recognize(piece) {
                    let box = mapped(line.boundingBox)
                    let middle = (1 - box.midY) * height
                    guard middle >= CGFloat(from), middle < CGFloat(to) else { continue }
                    result.append(RecognizedTextLine(
                        text: line.text,
                        boundingBox: box,
                        tokens: line.tokens.map { RecognizedTextToken(text: $0.text, boundingBox: mapped($0.boundingBox)) }
                    ))
                }
                from = to
            }
        }
        return result
    }

    /// The middle of the emptiest stretch of rows in the central half of an overlap.
    static func seam(in image: CGImage, between top: Int, and bottom: Int) -> Int {
        let quarter = (bottom - top) / 4
        let first = top + quarter, count = bottom - top - quarter * 2
        let fallback = (top + bottom) / 2
        guard count > 2,
              let strip = image.cropping(to: CGRect(x: 0, y: first, width: image.width, height: count)),
              let pixels = RGBImage(strip) else { return fallback }
        let ink = (0..<count).map { row -> Int in
            let start = row * pixels.width * 4
            var sum = 0
            for x in 1..<max(pixels.width, 2) where x < pixels.width {
                let step = abs(Int(pixels.pixels[start + x * 4 + 1]) - Int(pixels.pixels[start + x * 4 - 3]))
                if step > 12 { sum += step } // ignore noise and gradients
            }
            return sum
        }
        let least = ink.min() ?? 0
        var best = 0..<0, run = 0
        for row in 0...count {
            if row < count, ink[row] == least { continue }
            if row - run > best.count { best = run..<row }
            run = row + 1
        }
        return first + (best.lowerBound + best.upperBound) / 2
    }
}

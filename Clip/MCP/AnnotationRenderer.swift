import AppKit

/// Draws an AI client's marks onto an image. Coordinates are image pixels
/// with the origin at the top-left. Supported marks:
/// rect, ellipse, highlight (x, y, width, height), arrow (x1, y1, x2, y2)
/// and text (x, y, text). Each may carry "color" as #RRGGBB and "label".
enum AnnotationRenderer {
    static let types = ["rect", "ellipse", "highlight", "arrow", "text"]

    struct Output {
        let image: CGImage
        let drawn: Int
        /// Marks left out, as positions in the request with the reason.
        let skipped: [(index: Int, reason: String)]
    }

    static func render(base: NSImage, marks: [[String: Any]]) -> Output? {
        guard let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        guard let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: h)
        ctx.scaleBy(x: 1, y: -1)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let line = max(3, (min(w, h) / 220).rounded())
        let fontSize = max(16, (min(w, h) / 34).rounded())
        var skipped: [(index: Int, reason: String)] = []
        let canvas = CGRect(x: 0, y: 0, width: w, height: h)
        for (index, mark) in marks.enumerated() {
            let color = Self.color(mark["color"] as? String)
            let type = (mark["type"] as? String ?? "rect").lowercased()
            func skip(_ reason: String) { skipped.append((index, reason)) }
            let outside = "outside the image, which is \(cg.width) × \(cg.height) pixels"
            switch type {
            case "arrow":
                guard let x1 = num(mark["x1"]), let y1 = num(mark["y1"]),
                      let x2 = num(mark["x2"]), let y2 = num(mark["y2"]) else {
                    skip("arrow needs numbers x1, y1, x2, y2")
                    continue
                }
                guard canvas.contains(CGPoint(x: x1, y: y1)) || canvas.contains(CGPoint(x: x2, y: y2)) else {
                    skip(outside)
                    continue
                }
                drawArrow(from: CGPoint(x: x1, y: y1), to: CGPoint(x: x2, y: y2), color: color, width: line)
                if let label = mark["label"] as? String {
                    drawLabel(label, at: CGPoint(x: x1, y: y1), color: color, fontSize: fontSize)
                }
            case "text":
                guard let x = num(mark["x"]), let y = num(mark["y"]), let text = mark["text"] as? String, !text.isEmpty else {
                    skip("text needs numbers x, y and a non-empty text")
                    continue
                }
                guard canvas.contains(CGPoint(x: x, y: y)) else {
                    skip(outside)
                    continue
                }
                drawLabel(text, at: CGPoint(x: x, y: y), color: color, fontSize: fontSize)
            case "rect", "ellipse", "highlight":
                guard let x = num(mark["x"]), let y = num(mark["y"]),
                      let rw = num(mark["width"]), let rh = num(mark["height"]), rw > 0, rh > 0 else {
                    skip("\(type) needs numbers x, y, width, height, with width and height above 0")
                    continue
                }
                let rect = CGRect(x: x, y: y, width: rw, height: rh)
                guard canvas.intersects(rect) else {
                    skip(outside)
                    continue
                }
                if type == "highlight" {
                    (mark["color"] == nil ? NSColor.systemYellow : color).withAlphaComponent(0.35).setFill()
                    NSBezierPath(rect: rect).fill()
                } else {
                    let path = type == "ellipse"
                        ? NSBezierPath(ovalIn: rect)
                        : NSBezierPath(roundedRect: rect, xRadius: line * 1.5, yRadius: line * 1.5)
                    path.lineWidth = line
                    color.setStroke()
                    path.stroke()
                }
                if let label = mark["label"] as? String {
                    // Above the shape, or below it when there is no room at the top.
                    let above = rect.minY - fontSize * 1.8
                    let y = above >= 0 ? above : rect.maxY + line
                    drawLabel(label, at: CGPoint(x: rect.minX, y: y), color: color, fontSize: fontSize)
                }
            default:
                skip("unknown type \"\(type)\"; use \(types.joined(separator: ", "))")
            }
        }
        return ctx.makeImage().map { Output(image: $0, drawn: marks.count - skipped.count, skipped: skipped) }
    }

    private static func drawArrow(from a: CGPoint, to b: CGPoint, color: NSColor, width: CGFloat) {
        let angle = atan2(b.y - a.y, b.x - a.x)
        let head = width * 4.5
        let shaftEnd = CGPoint(x: b.x - cos(angle) * head * 0.8, y: b.y - sin(angle) * head * 0.8)
        let shaft = NSBezierPath()
        shaft.move(to: a)
        shaft.line(to: shaftEnd)
        shaft.lineWidth = width
        shaft.lineCapStyle = .round
        color.setStroke()
        shaft.stroke()
        let tip = NSBezierPath()
        tip.move(to: b)
        tip.line(to: CGPoint(x: b.x - cos(angle - .pi / 7) * head, y: b.y - sin(angle - .pi / 7) * head))
        tip.line(to: CGPoint(x: b.x - cos(angle + .pi / 7) * head, y: b.y - sin(angle + .pi / 7) * head))
        tip.close()
        color.setFill()
        tip.fill()
    }

    private static func drawLabel(_ text: String, at point: CGPoint, color: NSColor, fontSize: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let pad = fontSize * 0.35
        let box = CGRect(x: point.x, y: point.y, width: size.width + pad * 2, height: size.height + pad)
        color.setFill()
        NSBezierPath(roundedRect: box, xRadius: pad, yRadius: pad).fill()
        string.draw(at: CGPoint(x: box.minX + pad, y: box.minY + pad / 2))
    }

    private static func num(_ value: Any?) -> CGFloat? {
        (value as? NSNumber).map { CGFloat($0.doubleValue) }
    }

    static func color(_ hex: String?) -> NSColor {
        guard var hex = hex?.trimmingCharacters(in: .whitespaces), !hex.isEmpty else { return .systemRed }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return .systemRed }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

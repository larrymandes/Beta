import UIKit

// The comments sheet can outlive a reused cell or a dismissed context menu.
// Use the actual composited row, then animate an independent overlay. This
// doesn't depend on a Metal render pass or an account's sticker renderer.
final class PGCommentDust: UIImageView {
    private struct Grain {
        let color: UInt32
        let x: Float
        let y: Float
        let delay: Float
        let dx: Float
        let dy: Float
        let lifetime: Float
    }
    private var grains = [Grain]()
    private var started = 0.0
    private var driver: CADisplayLink?
    private var w = 0
    private var h = 0
    private let rgb = CGColorSpaceCreateDeviceRGB()
    private let bitmap = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).union(.byteOrder32Big)

    static func play(_ image: UIImage, frame: CGRect, in parent: UIView) {
        let overlay = PGCommentDust(image: image)
        overlay.frame = frame
        overlay.isUserInteractionEnabled = false
        overlay.layer.zPosition = 10
        parent.addSubview(overlay)
        if UIAccessibility.isReduceMotionEnabled || !overlay.prepare(image, frame: frame) {
            UIView.animate(withDuration: 0.22, animations: { overlay.alpha = 0 }, completion: { _ in overlay.removeFromSuperview() })
            return
        }
        let link = CADisplayLink(target: overlay, selector: #selector(PGCommentDust.step(_:)))
        overlay.driver = link
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
    }

    private func prepare(_ image: UIImage, frame: CGRect) -> Bool {
        guard let source = image.cgImage else { return false }
        let area = frame.insetBy(dx: -30, dy: -54)
        let scale = min(1.0, sqrt(120000 / (area.width * area.height)))
        w = Int(ceil(area.width * scale))
        h = Int(ceil(area.height * scale))
        guard let buffer = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: rgb, bitmapInfo: bitmap.rawValue),
              let data = buffer.data else { return false }
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        buffer.clear(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        buffer.draw(source, in: CGRect(x: 30 * scale, y: 54 * scale, width: frame.width * scale, height: frame.height * scale))
        grains.reserveCapacity(w * h / 5)
        for i in 0..<(w * h) {
            let color = pixels[i]
            guard color >> 24 > 7 else { continue }
            let x = Float(i % w)
            grains.append(Grain(color: color, x: x, y: Float(i / w),
                                delay: 0.24 * x / Float(w) + Float.random(in: 0...0.065),
                                dx: Float.random(in: -18...29) * Float(scale),
                                dy: Float.random(in: -52...10) * Float(scale),
                                lifetime: Float.random(in: 0.24...0.52)))
        }
        guard !grains.isEmpty else { return false }
        // Keep the original snapshot at 1:1 until the first simulation frame.
        contentMode = .center
        self.frame = area
        return true
    }

    @objc private func step(_ link: CADisplayLink) {
        if started == 0 { started = link.timestamp }
        let age = Float(link.timestamp - started)
        guard window != nil, age < 0.84 else {
            link.invalidate()
            driver = nil
            removeFromSuperview()
            return
        }
        var pixels = [UInt32](repeating: 0, count: w * h)
        for grain in grains {
            let t = max(0, (age - grain.delay) / grain.lifetime)
            if t >= 1 { continue }
            let x = Int(grain.x + grain.dx * t * t + 0.5)
            let y = Int(grain.y + grain.dy * t + 0.5)
            if x >= 0, x < w, y >= 0, y < h { pixels[y * w + x] = grain.color }
        }
        let bytes = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: bytes as CFData),
              let result = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                   space: rgb, bitmapInfo: bitmap, provider: provider, decode: nil,
                                   shouldInterpolate: true, intent: .defaultIntent) else { return }
        contentMode = .scaleToFill
        image = UIImage(cgImage: result)
        alpha = CGFloat(min(1, (0.84 - age) / 0.39))
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { driver?.invalidate(); driver = nil }
    }
}

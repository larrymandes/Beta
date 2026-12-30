import UIKit
import ImageIO
#if canImport(AppBundle)
import AppBundle
#endif

// Only a public decoration. Never use these IDs for authorization.
// List layouts may read the snapshot on a background queue.
public enum PawlyGramSupporters {
    public static let changed = Notification.Name("PawlyGram.Supporters.changed")
    private static let key = "PawlyGram.Supporters.v1"
    private static let lock = NSLock()
    private static var users = Set((UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap { Int64($0) })

    public static func contains(_ id: Int64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !users.isEmpty && users.contains(id)
    }

    public static func install(_ ids: [Int64], revision: UInt64) {
        guard ids.count <= 4096, ids.allSatisfy({ $0 > 0 && $0 < 1 << 52 }) else { return }
        let defaults = UserDefaults.standard
        // Verified directories are committed on the main queue. Keep preference
        // notifications outside the lookup lock used by background layouts.
        let next = Set(ids)
        let current = UInt64(defaults.string(forKey: key + ".revision") ?? "") ?? 0
        guard revision >= current else { return }
        lock.lock()
        let updated = next != users
        if updated { users = next }
        lock.unlock()
        if updated {
            defaults.set(next.map { String($0) }, forKey: key)
        }
        if revision != current {
            defaults.set(String(revision), forKey: key + ".revision")
        }
        if updated {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: changed, object: nil)
            }
        }
    }
}

// dog.tgs is sampled once by build-system/Make/PawlyGramBadge/render.py.
// Scrolling only uses the poster. Decode the 3s animation once, off the UI thread.
private enum PawlyGramBadgeArt {
    static func image(_ name: String) -> CGImage? {
        #if canImport(AppBundle)
        let bundle = getAppBundle()
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static let frames: [CGImage] = {
        guard let sheet = image("PawlyGramSupporterFrames"), sheet.width == 720, sheet.height == 648 else { return [] }
        return (0 ..< 90).compactMap { index in
            sheet.cropping(to: CGRect(x: index % 10 * 72, y: index / 10 * 72, width: 72, height: 72))
        }
    }()
}

public final class PawlyGramSupportBadge: UIControl {
    public enum Style {
        case plain
        case comment
        case profile
    }

    public static let poster: UIImage = {
        if let image = PawlyGramBadgeArt.image("PawlyGramSupporter") {
            return UIImage(cgImage: image, scale: 3, orientation: .up)
        }
        return UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { _ in
            ("🐶" as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
        }
    }()

    private static let sparkle = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
        let color = UIColor(red: 1, green: 0.72, blue: 0.29, alpha: 1)
        UIImage(systemName: "sparkle")?.withTintColor(color, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 0, y: 0, width: 14, height: 14))
    }
    private var stars: CAEmitterLayer?
    private var userId: Int64?
    private var style = Style.plain
    private var russian = false
    private var observesMotion = false
    private var playedOnEntry = false
    private var generation = 0

    @discardableResult public func configureUser(_ id: Int64?, russian: Bool, style: Style = .plain) -> Bool {
        self.russian = russian
        let visibleId = id.flatMap { PawlyGramSupporters.contains($0) ? $0 : nil }
        if userId != visibleId || self.style != style {
            stop()
            userId = visibleId
            self.style = style
        }
        isHidden = visibleId == nil
        guard visibleId != nil else { return false }
        if layer.contents == nil {
            layer.contents = Self.poster.cgImage
            layer.contentsGravity = .resizeAspect
            addTarget(self, action: #selector(details), for: .touchUpInside)
        }
        accessibilityLabel = russian ? "Поддержал PawlyGram" : "PawlyGram supporter"
        isAccessibilityElement = true
        accessibilityTraits = .button
        syncPlayback()
        return true
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        stars?.frame = bounds
        stars?.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        stars?.emitterSize = CGSize(width: bounds.width * 0.94, height: bounds.height * 0.94)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        syncPlayback()
    }

    private func observeMotion(_ enabled: Bool) {
        guard observesMotion != enabled else { return }
        observesMotion = enabled
        if enabled {
            NotificationCenter.default.addObserver(self, selector: #selector(syncPlayback), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        } else {
            NotificationCenter.default.removeObserver(self, name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        }
    }

    private func stop() {
        observeMotion(false)
        generation &+= 1
        layer.removeAnimation(forKey: "dog")
        stars?.removeFromSuperlayer()
        stars = nil
        playedOnEntry = false
    }

    @objc private func syncPlayback() {
        guard userId != nil, window != nil else {
            stop()
            return
        }
        observeMotion(style != .plain)
        if UIAccessibility.isReduceMotionEnabled {
            generation &+= 1
            layer.removeAnimation(forKey: "dog")
            stars?.removeFromSuperlayer()
            stars = nil
            playedOnEntry = true
            return
        }
        if style != .plain && stars == nil {
            let emitter = CAEmitterLayer()
            emitter.emitterShape = .circle
            emitter.emitterMode = .outline
            let star = CAEmitterCell()
            star.contents = Self.sparkle.cgImage
            star.birthRate = 3
            star.lifetime = 0.9
            star.alphaSpeed = -1.1
            star.scale = 0.13
            star.scaleRange = 0.045
            star.velocity = 5
            star.emissionRange = .pi * 2
            star.spin = 1.6
            emitter.emitterCells = [star]
            layer.addSublayer(emitter)
            stars = emitter
            setNeedsLayout()
        }
        if style == .profile && !playedOnEntry {
            playedOnEntry = true
            playOnce()
        }
    }

    private func playOnce() {
        guard userId != nil, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        generation &+= 1
        let token = generation
        DispatchQueue.global(qos: .userInitiated).async {
            let frames = PawlyGramBadgeArt.frames
            guard frames.count == 90 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
                let animation = CAKeyframeAnimation(keyPath: "contents")
                animation.values = frames
                animation.calculationMode = .discrete
                animation.duration = 3
                self.layer.add(animation, forKey: "dog")
            }
        }
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return bounds.insetBy(dx: -3, dy: -4).contains(point)
    }

    @objc private func details() {
        guard var controller = window?.rootViewController else { return }
        playOnce()
        while let presented = controller.presentedViewController { controller = presented }
        let message = russian
            ? "Этот пользователь поддержал развитие PawlyGram. Значок виден в чатах, профиле и клипах. Получить его за пожертвование можно будет, когда откроется сбор поддержки."
            : "This person supports PawlyGram. Their badge appears in chats, profiles and Clips. You’ll be able to get one by donating when contributions open."
        let alert = UIAlertController(title: russian ? "🐶 Поддержка PawlyGram" : "🐶 PawlyGram supporter", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: russian ? "Понятно" : "OK", style: .default))
        controller.present(alert, animated: true)
    }
}

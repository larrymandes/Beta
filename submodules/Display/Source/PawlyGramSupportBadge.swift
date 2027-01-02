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

// PawlyGramSupporter.tgs is sampled offline by build-system/Make/PawlyGramBadge/render.py.
// Scrolling only uses the poster. Decode the 3s animation once, off the UI thread.
public enum PawlyGramBadgeArt {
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

    // 15 x 12 cells, each with a two-pixel transparent gutter. The sheet
    // moves one texture window, so no frame needs to be cropped during playback.
    public static func loadHeroAtlas() -> CGImage? {
        guard let atlas = image("PawlyGramSupportHeroFrames"),
              atlas.width == 2700, atlas.height == 2160 else { return nil }
        return atlas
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

    // A separate poster avoids displaying the 24 pt inline badge while a
    // sticker decoder starts. Only the visible sheet owns its larger frames.
    public static let heroPoster: UIImage = {
        guard let image = PawlyGramBadgeArt.image("PawlyGramSupportHero") else { return PawlyGramSupportBadge.poster }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }()

    private static let sparkle = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
        let color = UIColor(red: 1, green: 0.72, blue: 0.29, alpha: 1)
        UIImage(systemName: "sparkle")?.withTintColor(color, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 0, y: 0, width: 14, height: 14))
    }
    // A single small, composited emitter per visible badge. Never run a
    // display link, sticker decoder or repeating dog animation in a list.
    public static func makeParticles(large: Bool) -> CAEmitterLayer {
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .circle
        emitter.emitterMode = .outline
        let star = CAEmitterCell()
        star.contents = sparkle.cgImage
        star.birthRate = large ? 10 : 5
        star.lifetime = large ? 1.4 : 0.95
        star.alphaSpeed = -1.0 / star.lifetime
        star.scale = (large ? 10 : 4.5) / CGFloat(sparkle.cgImage?.width ?? 14)
        star.scaleRange = star.scale * 0.35
        star.velocity = large ? 8 : 6
        star.velocityRange = star.velocity * 0.35
        star.emissionRange = .pi * 2
        star.spin = 1.4
        emitter.emitterCells = [star]
        emitter.beginTime = CACurrentMediaTime() - 0.75
        return emitter
    }

    public static func layoutParticles(_ emitter: CAEmitterLayer, in bounds: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        emitter.frame = bounds
        emitter.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        if bounds.width >= 64 {
            emitter.emitterSize = CGSize(width: bounds.width * 0.86, height: bounds.height * 0.74)
        } else {
            emitter.emitterSize = CGSize(width: bounds.width * 0.94, height: bounds.height * 0.94)
        }
        CATransaction.commit()
    }

    private var dog: UIImageView?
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
        // Chat rows and navigation titles own the tap, including the space occupied by the badge.
        isUserInteractionEnabled = visibleId != nil && style != .plain
        guard visibleId != nil else { return false }
        if dog == nil {
            let image = UIImageView(image: Self.poster)
            image.contentMode = .scaleAspectFit
            image.frame = bounds
            addSubview(image)
            dog = image
            addTarget(self, action: #selector(details), for: .touchUpInside)
        }
        accessibilityLabel = russian ? "Поддержал PawlyGram" : "PawlyGram supporter"
        isAccessibilityElement = true
        accessibilityTraits = isUserInteractionEnabled ? .button : .image
        syncPlayback()
        return true
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        dog?.frame = bounds
        if let stars { Self.layoutParticles(stars, in: bounds) }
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
        dog?.layer.removeAnimation(forKey: "dog")
        stars?.removeFromSuperlayer()
        stars = nil
        playedOnEntry = false
    }

    @objc private func syncPlayback() {
        guard userId != nil, window != nil else {
            stop()
            return
        }
        observeMotion(true)
        if UIAccessibility.isReduceMotionEnabled {
            generation &+= 1
            dog?.layer.removeAnimation(forKey: "dog")
            stars?.removeFromSuperlayer()
            stars = nil
            playedOnEntry = true
            return
        }
        if stars == nil {
            let emitter = Self.makeParticles(large: false)
            Self.layoutParticles(emitter, in: bounds)
            layer.insertSublayer(emitter, at: 0)
            stars = emitter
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
                self.dog?.layer.add(animation, forKey: "dog")
            }
        }
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return isUserInteractionEnabled && !isHidden && bounds.insetBy(dx: -3, dy: -4).contains(point)
    }

    public static var presentSupport: ((UIViewController, Bool) -> Void)?

    @objc private func details() {
        guard isUserInteractionEnabled, style != .plain, let userId, PawlyGramSupporters.contains(userId),
              var controller = window?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        guard !controller.isBeingDismissed, !controller.isBeingPresented else { return }
        // Avoid animating the small badge underneath the sheet.
        generation &+= 1
        dog?.layer.removeAnimation(forKey: "dog")
        Self.presentSupport?(controller, russian)
    }
}

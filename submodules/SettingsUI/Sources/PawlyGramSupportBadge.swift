import UIKit
import TelegramCore
import AppBundle
import Lottie

// Public decoration only. Never consult this list when authorizing editor actions.
public final class PawlyGramSupportBadge: UIControl {
    private static let key = "PawlyGram.Supporters.v1"
    private static var users = Set((UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap { Int64($0) })
    public static func install(_ ids: [Int64], revision: UInt64) {
        let defaults = UserDefaults.standard
        guard revision >= (UInt64(defaults.string(forKey: key + ".revision") ?? "") ?? 0),
              ids.count <= 4096, ids.allSatisfy({ $0 > 0 && $0 < 1 << 52 }) else { return }
        let next = Set(ids)
        if next != users {
            users = next
            defaults.set(next.map { String($0) }, forKey: key)
        }
        defaults.set(String(revision), forKey: key + ".revision")
    }

    private static let dog: Animation? = {
        guard let url = getAppBundle().url(forResource: "PawlyGramSupporter", withExtension: "json") else { return nil }
        return Animation.filepath(url.path)
    }()
    private var dogView: AnimationView?
    private var stars: CAEmitterLayer?
    private var russian = false

    @discardableResult public func configure(_ peer: EnginePeer.Id?, russian: Bool) -> Bool {
        self.russian = russian
        let enabled = peer.map { $0.namespace == Namespaces.Peer.CloudUser && Self.users.contains($0.id._internalGetInt64Value()) } ?? false
        isHidden = !enabled
        guard enabled else {
            dogView?.pause()
            stars?.birthRate = 0
            return false
        }
        accessibilityLabel = russian ? "Поддержал PawlyGram" : "PawlyGram supporter"
        isAccessibilityElement = true
        accessibilityTraits = .button
        if dogView == nil {
            addTarget(self, action: #selector(details), for: .touchUpInside)
            let dog = AnimationView(animation: Self.dog, configuration: LottieConfiguration(renderingEngine: .mainThread, decodingStrategy: .codable))
            dog.contentMode = .scaleAspectFit
            dog.isUserInteractionEnabled = false
            dog.loopMode = .loop
            dog.backgroundBehavior = .pauseAndRestore
            addSubview(dog)
            dogView = dog
            if Self.dog == nil {
                let fallback = UILabel()
                fallback.text = "🐶"
                fallback.textAlignment = .center
                fallback.font = .systemFont(ofSize: 15)
                fallback.tag = 72
                addSubview(fallback)
            }
            let emitter = CAEmitterLayer()
            emitter.emitterShape = .circle
            emitter.emitterMode = .outline
            let star = CAEmitterCell()
            let sparkle = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
                let color = UIColor(red: 1, green: 0.72, blue: 0.29, alpha: 1)
                UIImage(systemName: "sparkle")?.withTintColor(color, renderingMode: .alwaysOriginal).draw(in: CGRect(x: 0, y: 0, width: 14, height: 14))
            }
            star.contents = sparkle.cgImage
            star.birthRate = 8
            star.lifetime = 1.15
            star.alphaSpeed = -0.85
            star.scale = 0.13
            star.scaleRange = 0.045
            star.velocity = 4
            star.emissionRange = .pi * 2
            star.spin = 1.5
            emitter.emitterCells = [star]
            layer.insertSublayer(emitter, at: 0)
            stars = emitter
        }
        syncPlayback()
        return true
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        dogView?.frame = bounds
        viewWithTag(72)?.frame = bounds
        stars?.frame = bounds
        stars?.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        stars?.emitterSize = CGSize(width: bounds.width * 0.9, height: bounds.height * 0.9)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        syncPlayback()
    }

    private func syncPlayback() {
        let play = window != nil && !isHidden && !UIAccessibility.isReduceMotionEnabled
        stars?.birthRate = play ? 1 : 0
        if play {
            if dogView?.isAnimationPlaying == false { dogView?.play() }
        } else { dogView?.pause() }
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return bounds.insetBy(dx: -3, dy: -4).contains(point)
    }

    @objc private func details() {
        guard var controller = window?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        let message = russian
            ? "Этот пользователь поддержал развитие PawlyGram. Значок виден в профиле и комментариях к клипам. Получить его за пожертвование можно будет, когда откроется сбор поддержки."
            : "This person supports PawlyGram. Their badge appears here and in Clips comments. You’ll be able to get one by donating when contributions open."
        let alert = UIAlertController(title: russian ? "🐶 Поддержка PawlyGram" : "🐶 PawlyGram supporter", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: russian ? "Понятно" : "OK", style: .default))
        controller.present(alert, animated: true)
    }
}

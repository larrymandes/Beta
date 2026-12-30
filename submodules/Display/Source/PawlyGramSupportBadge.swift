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

    public static var openSupportLink: ((String) -> Void)?

    @objc private func details() {
        guard var controller = window?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        guard !(controller is PGSupportSheet), !controller.isBeingDismissed else { return }
        playOnce()
        let sheet = PGSupportSheet()
        sheet.russian = russian
        sheet.modalPresentationStyle = .pageSheet
        if let presentation = sheet.sheetPresentationController {
            presentation.prefersGrabberVisible = true
            if #available(iOS 16.0, *) {
                presentation.detents = [.custom { min(558, $0.maximumDetentValue) }, .large()]
            }
        }
        controller.present(sheet, animated: true)
    }
}

private final class PGSupportSheet: UIViewController {
    var russian = false

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    private func label(_ text: String, _ style: UIFont.TextStyle, color: UIColor = .label) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        return label
    }

    private func detail(_ symbol: String, _ title: String, _ body: String, _ tint: UIColor) -> UIView {
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = tint
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 26).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let text = UIStackView(arrangedSubviews: [label(title, .headline), label(body, .subheadline, color: .secondaryLabel)])
        text.axis = .vertical
        text.spacing = 3
        let row = UIStackView(arrangedSubviews: [icon, text])
        row.alignment = .top
        row.spacing = 14
        return row
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        let hero = UIView()
        let badge = UIImageView(image: PawlyGramSupportBadge.poster)
        badge.backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)
        badge.layer.cornerRadius = 42
        badge.contentMode = .scaleAspectFit
        badge.clipsToBounds = true
        hero.addSubview(badge)
        let title = label(tr("Поддержка PawlyGram", "Supporting PawlyGram"), .title2)
        title.textAlignment = .center
        title.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 23, weight: .bold))
        let intro = label(tr("Этот пользователь помог развитию PawlyGram и получил значок с собачкой.", "This person helped PawlyGram grow and received a puppy badge."), .body, color: .secondaryLabel)
        intro.textAlignment = .center
        let body = UIStackView(arrangedSubviews: [
            hero, title, intro,
            detail("sparkles", tr("Значок рядом с именем", "A badge by your name"),
                   tr("Виден в профиле, чатах и комментариях PawlyGram. Сохраняет ваш эмодзи-статус.", "Visible in profiles, chats and comments alongside your emoji status."), .systemOrange),
            detail("bubble.left.and.bubble.right.fill", tr("Как помочь", "How to help"),
                   tr("Приём платежей пока не открыт. Следите за новостями канала или напишите владельцу проекта.", "Payments aren’t open yet. Follow the project channel or message its owner."), .systemIndigo)
        ])
        body.axis = .vertical
        body.spacing = 17
        body.setCustomSpacing(6, after: title)
        let contact = UIButton(type: .system)
        contact.setTitle(tr("Написать @fucklarin", "Message @fucklarin"), for: .normal)
        contact.addTarget(self, action: #selector(contactOwner), for: .touchUpInside)
        let support = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.title = tr("Поддержать", "Support PawlyGram")
        config.image = UIImage(systemName: "paperplane.fill")
        config.imagePadding = 8
        config.baseBackgroundColor = .systemBlue
        support.configuration = config
        support.accessibilityHint = tr("Открыть канал PawlyGram", "Open the PawlyGram channel")
        support.addTarget(self, action: #selector(openChannel), for: .touchUpInside)
        let close = UIButton(type: .close)
        close.addTarget(self, action: #selector(closeSheet), for: .touchUpInside)
        for item in [scroll, support, contact, close] as [UIView] { view.addSubview(item) }
        scroll.addSubview(body)
        for item in [scroll, body, badge, support, contact, close] as [UIView] { item.translatesAutoresizingMaskIntoConstraints = false }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            close.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
            close.widthAnchor.constraint(equalToConstant: 40), close.heightAnchor.constraint(equalToConstant: 40),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: contact.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 14),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -10),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            hero.heightAnchor.constraint(equalToConstant: 84),
            badge.centerXAnchor.constraint(equalTo: hero.centerXAnchor), badge.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            badge.heightAnchor.constraint(equalToConstant: 84), badge.widthAnchor.constraint(equalToConstant: 84),
            contact.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            contact.bottomAnchor.constraint(equalTo: support.topAnchor, constant: -4),
            contact.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            support.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
            support.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            support.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            support.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
        ])
    }

    @objc private func closeSheet() { dismiss(animated: true) }
    @objc private func contactOwner() { open("https://t.me/fucklarin") }
    @objc private func openChannel() { open("https://t.me/pawlygram") }

    private func open(_ url: String) {
        dismiss(animated: true) { PawlyGramSupportBadge.openSupportLink?(url) }
    }
}

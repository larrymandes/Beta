import UIKit
import Display
import AsyncDisplayKit
import SafariServices

final class BetaClipsController: ViewController {
    private let feed: BetaClipsFeed
    var shareLink: ((URL) -> Void)?
    private var consecutiveFailures = 0
    private let player = BetaClipsPlayer(frame: .zero)
    private let shade = CAGradientLayer()
    private let tabs = UISegmentedControl(items: ["For you", "Added"])
    private let rail = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let info = UIView()
    private let avatar = UIImageView()
    private let nameLabel = UILabel()
    private let audience = UILabel()
    private let caption = UILabel()
    private let joinButton = UIButton(type: .system)
    private let empty = UIButton(type: .system)
    private let feedHost = UIView()
    private let openFeed = UIButton(type: .system)
    private let miniClose = UIButton(type: .system)
    private var counters: [UILabel] = []
    private var avatarTask: URLSessionDataTask?
    private var index = 0
    private var showing = false
    private var mini = false
    private var pendingNext = false
    private var current: BetaClip? { feed.items.indices.contains(index) ? feed.items[index] : nil }
    var openChats: (() -> Void)?

    init(accountKey: String) {
        self.feed = BetaClipsFeed(accountKey: accountKey)
        super.init(navigationBarPresentationData: nil)
        statusBar.statusBarStyle = .White
        tabBarItem.title = "Clips"
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
            UIColor.black.setFill()
            UIBezierPath(roundedRect: CGRect(x: 1, y: 7, width: 4, height: 16), cornerRadius: 2).fill()
            let shape = UIBezierPath(roundedRect: CGRect(x: 7, y: 2, width: 21, height: 26), cornerRadius: 6)
            shape.move(to: CGPoint(x: 14, y: 9))
            shape.addLine(to: CGPoint(x: 22, y: 15))
            shape.addLine(to: CGPoint(x: 14, y: 21))
            shape.close()
            shape.usesEvenOddFillRule = true
            shape.fill()
        }.withRenderingMode(.alwaysTemplate)
        tabBarItem.image = icon
        tabBarItem.selectedImage = icon
        feed.changed = { [weak self] in self?.received() }
        player.ended = { [weak self] in
            self?.consecutiveFailures = 0
            self?.move(1, automatic: true)
        }
        player.unavailable = { [weak self] in
            guard let self else { return }
            self.consecutiveFailures += 1
            if self.consecutiveFailures < 3 { self.move(1, automatic: true) }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init(coder: NSCoder) { fatalError() }

    deinit {
        avatarTask?.cancel()
        player.removeFromSuperview()
        NotificationCenter.default.removeObserver(self)
    }

    override func loadDisplayNode() {
        displayNode = ASDisplayNode()
        let root: UIView = displayNode.view
        root.backgroundColor = .black
        feedHost.isUserInteractionEnabled = false
        feedHost.accessibilityElementsHidden = true
        feedHost.clipsToBounds = true
        let cover = UIView()
        cover.backgroundColor = .black
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        feedHost.addSubview(cover)
        root.addSubview(feedHost)
        feed.host = feedHost
        root.addSubview(player)
        shade.colors = [UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.82).cgColor]
        shade.locations = [0, 0.21, 0.59, 1]
        root.layer.addSublayer(shade)
        player.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        player.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
        miniClose.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        miniClose.tintColor = .white
        miniClose.accessibilityLabel = "Close clip"
        miniClose.addTarget(self, action: #selector(closeMini), for: .touchUpInside)
        miniClose.isHidden = true
        player.addSubview(miniClose)

        tabs.overrideUserInterfaceStyle = .dark
        tabs.selectedSegmentIndex = 0
        tabs.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        tabs.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.24)
        tabs.setTitleTextAttributes([.foregroundColor: UIColor.white.withAlphaComponent(0.78), .font: UIFont.systemFont(ofSize: 15, weight: .medium)], for: .normal)
        tabs.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)], for: .selected)
        tabs.layer.cornerRadius = 21
        tabs.layer.masksToBounds = true
        root.addSubview(tabs)

        rail.layer.cornerRadius = 25
        rail.clipsToBounds = true
        root.addSubview(rail)
        for (number, symbol) in ["heart.fill", "bubble.left.fill", "arrowshape.turn.up.right.fill", "ellipsis"].enumerated() {
            let button = UIButton(type: .system)
            button.tintColor = .white
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .bold)), for: .normal)
            button.accessibilityLabel = ["Likes", "Comments", "Share", "More"][number]
            button.frame = CGRect(x: 0, y: CGFloat(number * 68), width: 50, height: number == 3 ? 50 : 44)
            if number < 2 {
                button.isUserInteractionEnabled = false
                button.accessibilityTraits = [.button, .notEnabled]
            } else if number == 2 {
                button.addTarget(self, action: #selector(shareClip), for: .touchUpInside)
            } else {
                button.showsMenuAsPrimaryAction = true
                button.menu = menu()
            }
            rail.contentView.addSubview(button)
            if number < 3 {
                let count = UILabel(frame: CGRect(x: 0, y: CGFloat(number * 68 + 40), width: 50, height: 18))
                count.font = .systemFont(ofSize: 12, weight: .semibold)
                count.textColor = .white
                count.textAlignment = .center
                rail.contentView.addSubview(count)
                counters.append(count)
            }
        }
        root.addSubview(info)
        for label in [nameLabel, audience, caption] {
            label.textColor = .white
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            info.addSubview(label)
        }
        caption.numberOfLines = 2
        caption.font = .systemFont(ofSize: 15)
        audience.font = .systemFont(ofSize: 12)
        audience.textColor = UIColor.white.withAlphaComponent(0.77)
        avatar.layer.cornerRadius = 18
        avatar.clipsToBounds = true
        avatar.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        avatar.contentMode = .scaleAspectFill
        info.addSubview(avatar)
        joinButton.setTitle("Join", for: .normal)
        joinButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        joinButton.setTitleColor(.white, for: .normal)
        joinButton.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        joinButton.layer.cornerRadius = 18
        joinButton.isUserInteractionEnabled = false
        joinButton.accessibilityTraits = [.button, .notEnabled]
        info.addSubview(joinButton)
        empty.tintColor = .white
        empty.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.layer.cornerRadius = 20
        empty.layer.cornerCurve = .continuous
        empty.titleLabel?.numberOfLines = 0
        empty.titleLabel?.textAlignment = .center
        empty.addTarget(self, action: #selector(refresh), for: .touchUpInside)
        root.addSubview(empty)
        openFeed.setTitle("Verify with TikTok", for: .normal)
        openFeed.addTarget(self, action: #selector(openCurrentFeed), for: .touchUpInside)
        openFeed.isHidden = true
        root.addSubview(openFeed)
        rail.isHidden = true
        info.isHidden = true
        displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let size = layout.size
        let rect = CGRect(origin: .zero, size: size)
        feedHost.frame = rect
        if !mini { player.frame = rect }
        shade.frame = rect
        let top = max(layout.statusBarHeight ?? 0, layout.safeInsets.top) + 10
        let bottom = size.height - max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom + 58) - 14
        let left = layout.safeInsets.left + 16
        tabs.frame = CGRect(x: (size.width - 218) / 2, y: top, width: 218, height: 42)
        rail.frame = CGRect(x: size.width - layout.safeInsets.right - 62, y: max(top + 46, bottom - 360), width: 50, height: 254)
        empty.frame = CGRect(x: 20, y: size.height / 2 - 60, width: size.width - 40, height: 120)
        openFeed.frame = CGRect(x: 20, y: empty.frame.maxY + 8, width: size.width - 40, height: 48)
        info.frame = CGRect(x: left, y: bottom - 84, width: size.width - left - layout.safeInsets.right - 18, height: 84)
        layoutInfo()
    }

    private func layoutInfo() {
        let w = info.bounds.width
        guard w > 140 else { return }
        let titleWidth = min(w - 138, max(nameLabel.intrinsicContentSize.width, audience.intrinsicContentSize.width))
        let h = min(40, caption.sizeThatFits(CGSize(width: w, height: 40)).height)
        let y = 84 - h - 46
        avatar.frame = CGRect(x: 0, y: y, width: 36, height: 36)
        nameLabel.frame = CGRect(x: 44, y: y, width: titleWidth, height: 19)
        audience.frame = CGRect(x: 44, y: y + 19, width: titleWidth, height: 16)
        joinButton.frame = CGRect(x: 54 + titleWidth, y: y, width: 82, height: 36)
        caption.frame = CGRect(x: 0, y: 84 - h, width: w, height: h)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showing = true
        if mini { restore() } else { render() }
        feed.open()
        received()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        showing = false
        if !mini { suspend() }
    }

    private func suspend() {
        avatarTask?.cancel()
        feed.stop()
        pendingNext = false
        player.clear()
    }

    @objc private func background() {
        if mini { restore() }
        suspend()
    }

    @objc private func foreground() {
        if showing {
            render()
            feed.open()
        }
    }

    private func received() {
        guard showing || mini else { return }
        openFeed.isHidden = !feed.requiresVerification || feed.loading
        if feed.requiresVerification && pendingNext { pendingNext = false }
        if feed.items.isEmpty {
            index = 0
            pendingNext = false
            player.clear()
            render()
            return
        }
        if pendingNext && index + 1 < feed.items.count {
            pendingNext = false
            move(1, automatic: true)
        } else if current == nil || info.isHidden {
            render()
        } else if pendingNext && !feed.loading {
            pendingNext = false
            if consecutiveFailures == 0 { render() }
        }
    }

    private func render() {
        openFeed.isHidden = !feed.requiresVerification || feed.loading
        empty.isHidden = current != nil
        info.isHidden = current == nil
        rail.isHidden = current == nil
        guard let clip = current else {
            let login = feed.needsLogin && !feed.loading
            empty.backgroundColor = login ? .systemBlue : .clear
            if login {
                empty.setTitle("Sign in to TikTok\nPhone, email or QR code", for: .normal)
                return
            }
            empty.setTitle(feed.loading ? "Loading clips…" : "\(feed.issue)\nTap to retry", for: .normal)
            return
        }
        player.show(clip, session: feed.details)
        nameLabel.text = clip.author
        audience.text = clip.followers.map { "\(compact($0)) subscribers" } ?? "@\(clip.handle)"
        caption.text = clip.caption
        layoutInfo()
        for (label, value) in zip(counters, clip.counts) { label.text = value.map { compact($0) } ?? "–" }
        avatarTask?.cancel()
        avatar.image = UIImage(systemName: "person.crop.circle.fill")
        avatar.tintColor = .white
        if let url = clip.avatar {
            avatarTask = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                guard let data, let image = UIImage(data: data) else { return }
                DispatchQueue.main.async { [weak self] in
                    if self?.current?.id == clip.id { self?.avatar.image = image }
                }
            }
            avatarTask?.resume()
        }
    }

    private func compact(_ value: Int) -> String {
        if value < 1000 { return String(value) }
        let divisor = value >= 1_000_000 ? 1_000_000.0 : 1000.0
        let number = String(format: "%.1f", Double(value) / divisor).replacingOccurrences(of: ".0", with: "")
        return number + (value >= 1_000_000 ? "M" : "K")
    }

    @objc private func tap() {
        if mini { returnToClips?() } else { player.toggle() }
    }

    var returnToClips: (() -> Void)?

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: player.superview)
        if mini {
            guard let window = player.window else { return }
            let safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 8, dy: 8)
            player.frame.origin = CGPoint(x: max(safe.minX, min(safe.maxX - player.bounds.width, player.frame.minX + translation.x)),
                                          y: max(safe.minY, min(safe.maxY - player.bounds.height, player.frame.minY + translation.y)))
            gesture.setTranslation(.zero, in: window)
            return
        }
        if gesture.state == .changed {
            player.transform = CGAffineTransform(translationX: 0, y: translation.y * 0.7)
        } else if gesture.state == .ended || gesture.state == .cancelled {
            let dy = translation.y + gesture.velocity(in: view).y * 0.12
            if gesture.state == .ended && abs(dy) > 85 && (dy < 0 || index > 0) {
                move(dy < 0 ? 1 : -1)
            } else {
                UIView.animate(withDuration: 0.22) { self.player.transform = .identity }
                if dy > 85 && index == 0 && !feed.requiresVerification { refresh() }
            }
        }
    }

    private func move(_ step: Int, automatic: Bool = false) {
        guard showing || mini, current != nil else { return }
        if !automatic { consecutiveFailures = 0 }
        player.transform = .identity
        let target = index + step
        guard target >= 0 else { return }
        if target >= feed.items.count {
            if feed.requiresVerification {
                openFeed.isHidden = false
                return
            }
            feed.open()
            if feed.loading {
                pendingNext = true
                return
            }
        }
        pendingNext = false
        index = min(target, feed.items.count - 1)
        if !mini && !automatic && !UIAccessibility.isReduceMotionEnabled {
            player.transform = CGAffineTransform(translationX: 0, y: CGFloat(step) * player.bounds.height)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.player.transform = .identity
            }
        }
        render()
        if feed.items.count - index < 3 { feed.open() }
    }

    @objc private func openCurrentFeed() {
        guard !feed.loading else { return }
        let screen = feed.login(qr: nil) { [weak self] in
            self?.feed.open()
            self?.received()
        }
        present(screen, animated: true)
    }

    @objc private func refresh() {
        if feed.requiresVerification {
            openCurrentFeed()
            return
        }
        if feed.needsLogin && !feed.loading {
            let options = UIAlertController(title: "Sign in to TikTok", message: "Sign in on TikTok, then tap Done to load For You.", preferredStyle: .actionSheet)
            for (title, qr) in [("Phone or email", false), ("QR code", true)] {
                options.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                    guard let self else { return }
                    let screen = self.feed.login(qr: qr) { [weak self] in
                        guard let self else { return }
                        self.feed.open()
                        self.received()
                    }
                    self.present(screen, animated: true)
                })
            }
            options.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            options.popoverPresentationController?.sourceView = empty
            options.popoverPresentationController?.sourceRect = empty.bounds
            present(options, animated: true)
            return
        }
        consecutiveFailures = 0
        feed.open()
        received()
    }

    @objc private func shareClip() {
        guard let link = current?.link else { return }
        shareLink?(link)
    }

    private func menu() -> UIMenu {
        return UIMenu(children: [
            UIAction(title: "Share", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.shareClip() },
            UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { [weak self] _ in
                if let url = self?.current?.link { UIPasteboard.general.url = url }
            },
            UIAction(title: "Watch in Chats", image: UIImage(systemName: "pip.enter")) { [weak self] _ in self?.watchInChats() },
            UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.refresh() },
            UIAction(title: "Disconnect TikTok", image: UIImage(systemName: "person.crop.circle.badge.minus"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                self.feed.disconnect()
                self.received()
            },
            UIAction(title: "Open in TikTok", image: UIImage(systemName: "safari")) { [weak self] _ in
                if let url = self?.current?.link { self?.present(SFSafariViewController(url: url), animated: true) }
            }
        ])
    }

    private func watchInChats() {
        guard let window = view.window, current != nil else { return }
        mini = true
        player.transform = .identity
        let original = player.convert(player.bounds, to: window)
        window.addSubview(player)
        player.frame = original
        player.layer.cornerRadius = 16
        miniClose.frame = CGRect(x: 0, y: 0, width: 36, height: 36)
        miniClose.isHidden = false
        UIView.animate(withDuration: 0.28) {
            self.player.frame = CGRect(x: window.bounds.width - 136, y: window.safeAreaInsets.top + 52, width: 124, height: 220)
        }
        openChats?()
    }

    private func restore() {
        mini = false
        miniClose.isHidden = true
        player.layer.cornerRadius = 0
        displayNode.view.insertSubview(player, aboveSubview: feedHost)
        player.frame = view.bounds
    }

    @objc private func closeMini() {
        restore()
        if !showing { suspend() }
    }
}

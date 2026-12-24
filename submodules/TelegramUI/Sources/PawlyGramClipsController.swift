import UIKit
import Display
import AsyncDisplayKit
import SafariServices
import SwiftSignalKit

private final class ClipGestures: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var node = touch.view
        while let view = node {
            if view is UIControl { return false }
            node = view.superview
        }
        return true
    }
}

final class PawlyGramClipsController: ViewController {
    private let feed: PawlyGramClipsFeed
    var takeAudio: ((@escaping (Bool) -> Void) -> Disposable?)?
    private var audioLease: Disposable?
    private var audioGeneration = 0
    var shareLink: ((URL) -> Void)?
    private let gestureFilter = ClipGestures()
    private let miniExpand = UIButton(type: .system)
    private let handle = UIView()
    private var miniOrigin = CGPoint.zero
    private var miniDragging = false
    private let captionScroll = UIScrollView()
    private var expanded = false
    private var likeButton: UIButton?
    private var lastRendered: String?
    private var infoBottom: CGFloat = 0
    private var savedIndex = 0
    private var liked: [String: Bool] = [:]
    private var followed: [String: Bool] = [:]
    private var countDelta: [String: Int] = [:]
    private let speedTag = UILabel()
    private var boosting = false
    private var postedLink: URL?
    private var toast: UILabel?
    private lazy var social = PawlyGramClipsSocial(store: feed.store)
    private let player = PawlyGramClipsPlayer(frame: .zero)
    private let shade = CAGradientLayer()
    private let tabs = UISegmentedControl(items: ["Для вас", "Нравится"])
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
    private var current: PawlyGramClip? { feed.items.indices.contains(index) ? feed.items[index] : nil }
    var openChats: (() -> Void)?

    init(accountKey: String) {
        self.feed = PawlyGramClipsFeed(accountKey: accountKey)
        super.init(navigationBarPresentationData: nil)
        statusBar.statusBarStyle = .White
        tabBarItem.title = "Клипы"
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
        player.audioNeeded = { [weak self] active in self?.setAudio(active) }
        feed.postError = { [weak self] in self?.notice("Не удалось открыть этот ролик TikTok") }
        player.playbackFailed = { [weak self] in self?.render() }
        NotificationCenter.default.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init(coder: NSCoder) { fatalError() }

    private func setAudio(_ active: Bool) {
        if active {
            guard audioLease == nil else { return }
            let generation = audioGeneration
            audioLease = takeAudio? { [weak self] allowed in
                guard let self, generation == self.audioGeneration else { return }
                self.player.audible = allowed
            }
        } else {
            audioGeneration += 1
            audioLease?.dispose()
            audioLease = nil
            player.audible = false
        }
    }

    deinit {
        audioLease?.dispose()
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
        social.host = feedHost
        root.addSubview(player)
        shade.colors = [UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.82).cgColor]
        shade.locations = [0, 0.21, 0.59, 1]
        root.layer.addSublayer(shade)
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(tap))
        let dragGesture = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        for gesture in [tapGesture as UIGestureRecognizer, dragGesture] {
            gesture.delegate = gestureFilter
            player.addGestureRecognizer(gesture)
        }
        for button in [miniClose, miniExpand] {
            button.tintColor = .white
            button.layer.shadowOpacity = 0.6
            button.layer.shadowRadius = 3
            button.isHidden = true
            player.addSubview(button)
        }
        miniClose.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        miniClose.accessibilityLabel = "Закрыть"
        miniClose.addTarget(self, action: #selector(closeMini), for: .touchUpInside)
        miniExpand.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        miniExpand.accessibilityLabel = "Развернуть"
        miniExpand.addTarget(self, action: #selector(expandMini), for: .touchUpInside)
        handle.backgroundColor = UIColor.white.withAlphaComponent(0.8)
        handle.layer.cornerRadius = 2
        handle.isHidden = true
        player.addSubview(handle)
        let boost = UILongPressGestureRecognizer(target: self, action: #selector(boostSpeed(_:)))
        boost.minimumPressDuration = 0.32
        boost.delegate = gestureFilter
        player.addGestureRecognizer(boost)
        speedTag.text = "▶▶  2×"
        speedTag.textAlignment = .center
        speedTag.textColor = .white
        speedTag.font = .systemFont(ofSize: 15, weight: .bold)
        speedTag.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        speedTag.layer.cornerRadius = 16
        speedTag.clipsToBounds = true
        speedTag.isHidden = true
        root.addSubview(speedTag)
        tabs.addTarget(self, action: #selector(changeTab), for: .valueChanged)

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
            button.accessibilityLabel = ["Лайки", "Комментарии", "Поделиться", "Ещё"][number]
            button.frame = CGRect(x: 0, y: CGFloat(number * 68), width: 50, height: number == 3 ? 50 : 44)
            if number == 0 {
                likeButton = button
                button.addTarget(self, action: #selector(likeClip), for: .touchUpInside)
            } else if number == 1 {
                button.addTarget(self, action: #selector(comments), for: .touchUpInside)
            } else if number == 2 {
                button.addTarget(self, action: #selector(shareClip), for: .touchUpInside)
                let hold = UILongPressGestureRecognizer(target: self, action: #selector(repost(_:)))
                hold.minimumPressDuration = 0.55
                hold.cancelsTouchesInView = true
                button.addGestureRecognizer(hold)
                button.accessibilityHint = "Удерживайте для репоста в TikTok"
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
        captionScroll.showsVerticalScrollIndicator = true
        captionScroll.indicatorStyle = .white
        info.addSubview(captionScroll)
        captionScroll.addSubview(caption)
        caption.isUserInteractionEnabled = true
        caption.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleCaption)))
        caption.numberOfLines = 2
        caption.font = .systemFont(ofSize: 15)
        audience.font = .systemFont(ofSize: 12)
        audience.textColor = UIColor.white.withAlphaComponent(0.77)
        avatar.layer.cornerRadius = 18
        avatar.clipsToBounds = true
        avatar.backgroundColor = UIColor.white.withAlphaComponent(0.15)
        avatar.contentMode = .scaleAspectFill
        info.addSubview(avatar)
        joinButton.setTitle("Подписаться", for: .normal)
        joinButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        joinButton.setTitleColor(.white, for: .normal)
        joinButton.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        joinButton.layer.cornerRadius = 18
        joinButton.addTarget(self, action: #selector(follow), for: .touchUpInside)
        info.addSubview(joinButton)
        empty.tintColor = .white
        empty.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.layer.cornerRadius = 20
        empty.layer.cornerCurve = .continuous
        empty.titleLabel?.numberOfLines = 0
        empty.titleLabel?.textAlignment = .center
        empty.addTarget(self, action: #selector(refresh), for: .touchUpInside)
        root.addSubview(empty)
        openFeed.setTitle("Пройти проверку TikTok", for: .normal)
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
        speedTag.frame = CGRect(x: size.width / 2 - 44, y: top + 50, width: 88, height: 32)
        rail.frame = CGRect(x: size.width - layout.safeInsets.right - 62, y: max(top + 46, bottom - 360), width: 50, height: 254)
        empty.frame = CGRect(x: 20, y: size.height / 2 - 60, width: size.width - 40, height: 120)
        openFeed.frame = CGRect(x: 20, y: empty.frame.maxY + 8, width: size.width - 40, height: 48)
        infoBottom = bottom
        info.frame = CGRect(x: left, y: bottom - 84, width: size.width - left - layout.safeInsets.right - 18, height: 84)
        layoutInfo()
    }

    private func layoutInfo() {
        let w = info.bounds.width
        guard w > 140 else { return }
        let buttonWidth = min(112, w * 0.44)
        let titleWidth = max(0, min(w - 56 - buttonWidth, max(nameLabel.intrinsicContentSize.width, audience.intrinsicContentSize.width)))
        caption.numberOfLines = expanded ? 0 : 2
        let actual = ceil(caption.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height)
        let h = min(expanded ? min(300, infoBottom * 0.45) : 40, actual)
        info.frame = CGRect(x: info.frame.minX, y: infoBottom - h - 46, width: w, height: h + 46)
        let y: CGFloat = 0
        avatar.frame = CGRect(x: 0, y: y, width: 36, height: 36)
        nameLabel.frame = CGRect(x: 44, y: y, width: titleWidth, height: 19)
        audience.frame = CGRect(x: 44, y: y + 19, width: titleWidth, height: 16)
        joinButton.frame = CGRect(x: 54 + titleWidth, y: y, width: buttonWidth, height: 36)
        captionScroll.frame = CGRect(x: 0, y: 46, width: w, height: h)
        caption.frame = CGRect(x: 0, y: 0, width: w, height: actual)
        captionScroll.contentSize = caption.bounds.size
        captionScroll.isScrollEnabled = expanded && actual > h
        if !expanded { captionScroll.contentOffset = .zero }
    }

    @objc private func toggleCaption() {
        expanded.toggle()
        layoutInfo()
    }

    private func preload() {
        let nextIndex = index + 1
        player.prepare(feed.items.indices.contains(nextIndex) ? feed.items[nextIndex] : nil, session: feed.details)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showing = true
        if mini { restore() }
        if let url = postedLink {
            postedLink = nil
            openPost(url)
            return
        }
        feed.open()
        render()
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
        social.cancel()
        stopBoost()
        pendingNext = false
        player.clear()
        setAudio(false)
    }

    @objc private func background() {
        if mini { restore() }
        suspend()
    }

    @objc private func foreground() {
        if showing {
            feed.open()
            render()
        }
    }

    private func received() {
        guard showing || mini else { return }
        openFeed.isHidden = !feed.requiresVerification || feed.loading
        if feed.requiresVerification && pendingNext { pendingNext = false }
        if feed.items.isEmpty {
            index = 0
            pendingNext = false
            setAudio(false)
            render()
            return
        }
        preload()
        if pendingNext && index + 1 < feed.items.count {
            pendingNext = false
            move(1, automatic: true)
        } else if current == nil || info.isHidden {
            render()
        } else if pendingNext && !feed.loading {
            pendingNext = false
            render()
        }
    }

    private func render() {
        openFeed.isHidden = !feed.requiresVerification || feed.loading
        empty.isHidden = current != nil || feed.loading
        info.isHidden = current == nil
        rail.isHidden = current == nil
        guard let clip = current else {
            player.clear(loading: feed.loading)
            guard !feed.loading else { return }
            let login = feed.needsLogin
            empty.backgroundColor = login ? .systemBlue : .clear
            if login {
                empty.setTitle("Войти в TikTok\nТелефон, почта или QR-код", for: .normal)
                return
            }
            empty.setTitle("\(feed.issue)\nНажмите, чтобы повторить", for: .normal)
            return
        }
        if lastRendered != clip.id {
            stopBoost()
            social.cancel()
            expanded = false
            lastRendered = clip.id
        }
        player.show(clip, session: feed.details)
        preload()
        nameLabel.text = clip.author
        audience.text = clip.followers.map { "\(compact($0)) подп." } ?? "@\(clip.handle)"
        caption.text = clip.caption
        layoutInfo()
        for (label, value) in zip(counters, clip.counts) { label.text = value.map { compact($0) } ?? "–" }
        updateButtons()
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
        let number = String(format: "%.1f", Double(value) / divisor).replacingOccurrences(of: ".0", with: "").replacingOccurrences(of: ".", with: ",")
        return number + (value >= 1_000_000 ? " млн" : " тыс.")
    }

    @objc private func tap() {
        if expanded && !mini { toggleCaption(); return }
        player.toggle()
    }

    var returnToClips: (() -> Void)?

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: player.superview)
        if mini {
            guard let window = player.window else { return }
            let safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 8, dy: 8)
            if gesture.state == .began {
                miniOrigin = player.frame.origin
                let speed = gesture.velocity(in: window)
                miniDragging = gesture.location(in: player).y < 50 || abs(speed.x) > abs(speed.y) * 0.6
            }
            if miniDragging {
                let x = min(max(safe.minX, miniOrigin.x + translation.x), safe.maxX - player.bounds.width)
                let y = min(max(safe.minY, miniOrigin.y + translation.y), safe.maxY - player.bounds.height)
                player.frame.origin = CGPoint(x: x, y: y)
                if gesture.state == .ended || gesture.state == .cancelled {
                    let right = player.center.x + gesture.velocity(in: window).x * 0.1 >= safe.midX
                    UIView.animate(withDuration: 0.2) {
                        self.player.frame.origin.x = right ? safe.maxX - self.player.bounds.width : safe.minX
                    }
                }
            } else if gesture.state == .ended {
                let dy = translation.y + gesture.velocity(in: window).y * 0.08
                if abs(dy) > 35 { move(dy < 0 ? 1 : -1) }
            }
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
            let options = UIAlertController(title: "Войти в TikTok", message: "Войдите в TikTok и нажмите галочку, чтобы открыть рекомендации.", preferredStyle: .actionSheet)
            for (title, qr) in [("Телефон или почта", false), ("QR-код", true)] {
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
            options.addAction(UIAlertAction(title: "Отмена", style: .cancel))
            options.popoverPresentationController?.sourceView = empty
            options.popoverPresentationController?.sourceRect = empty.bounds
            present(options, animated: true)
            return
        }
        feed.open()
        received()
    }

    @objc private func boostSpeed(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            let at = gesture.location(in: player)
            guard !mini, current != nil, at.x >= player.bounds.width * 0.65,
                  at.y < rail.frame.minY, at.y > tabs.frame.maxY else { return }
            boosting = player.boost(true)
            speedTag.isHidden = !boosting
            if boosting { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } else if [.ended, .failed, .cancelled].contains(gesture.state) {
            stopBoost()
        }
    }

    private func stopBoost() {
        guard boosting else { return }
        boosting = false
        speedTag.isHidden = true
        _ = player.boost(false)
    }

    func openPost(_ url: URL) {
        guard showing else { postedLink = url; return }
        if mini { restore() }
        tabs.selectedSegmentIndex = 0
        index = 0
        pendingNext = false
        suspend()
        info.isHidden = true
        rail.isHidden = true
        empty.isHidden = true
        openFeed.isHidden = true
        player.clear(loading: true)
        feed.openPost(url)
    }

    @objc private func changeTab() {
        let likedOnly = tabs.selectedSegmentIndex == 1
        guard likedOnly != feed.likedOnly else { return }
        if likedOnly { savedIndex = index }
        suspend()
        feed.selectLiked(likedOnly)
        index = likedOnly ? 0 : min(savedIndex, max(0, feed.items.count - 1))
        feed.open()
        render()
    }

    private func updateButtons() {
        guard let clip = current else { return }
        if feed.likedOnly { liked[clip.id] = true }
        let selected = liked[clip.id] ?? false
        likeButton?.tintColor = selected ? .systemPink : .white
        likeButton?.accessibilityLabel = selected ? "Убрать лайк" : "Поставить лайк"
        if let likes = clip.counts[0] { counters.first?.text = compact(max(0, likes + (countDelta[clip.id] ?? 0))) }
        joinButton.setTitle(followed[clip.handle] == true ? "Отписаться" : "Подписаться", for: .normal)
        joinButton.titleLabel?.adjustsFontSizeToFitWidth = true
        likeButton?.isEnabled = !social.busy
        joinButton.isEnabled = !social.busy
    }

    private func notice(_ text: String) {
        toast?.removeFromSuperview()
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        label.layer.cornerRadius = 16
        label.clipsToBounds = true
        label.textAlignment = .center
        let width = max(120, view.bounds.width - 64)
        let height = label.sizeThatFits(CGSize(width: width - 18, height: 120)).height + 22
        label.frame = CGRect(x: 32, y: tabs.frame.maxY + 12, width: width, height: height)
        view.addSubview(label)
        toast = label
        DispatchQueue.main.asyncAfter(deadline: .now()+3) { [weak label] in label?.removeFromSuperview() }
    }

    @objc private func likeClip() { interact("like") }
    @objc private func follow() { interact("follow") }

    private func interact(_ action: String) {
        guard let clip = current, !social.busy else { return }
        let desired = action == "like" ? liked[clip.id] != true : followed[clip.handle] != true
        notice(action == "repost" ? "Репост в TikTok…" : "Обновляем TikTok…")
        social.perform(action, clip: clip, desired: desired) { [weak self] result in
            guard let self, self.current?.id == clip.id else { return }
            self.toast?.removeFromSuperview()
            if let error = result["error"] as? String {
                self.notice(error)
            } else if action == "like", let value = result["value"] as? Bool {
                self.liked[clip.id] = value
                if result["changed"] as? Bool == true { self.countDelta[clip.id,default:0] += value ? 1 : -1 }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if self.feed.likedOnly && !value {
                    self.feed.removeLiked(clip.id)
                    self.index = min(self.index, max(0, self.feed.items.count - 1))
                    if self.feed.items.isEmpty {
                        self.player.clear()
                        self.setAudio(false)
                        self.feed.open()
                    }
                    self.render()
                }
            } else if action == "follow", let value = result["value"] as? Bool {
                self.followed[clip.handle] = value
            } else if result["ok"] as? Bool == true {
                self.notice("Репост опубликован в TikTok")
            }
            self.updateButtons()
        }
        updateButtons()
    }

    @objc private func comments() {
        guard let clip = current, !social.busy else { return }
        let nav = UINavigationController(rootViewController: PawlyGramClipComments(social: social, clip: clip))
        nav.modalPresentationStyle = .pageSheet
        nav.sheetPresentationController?.detents = [.medium(), .large()]
        nav.sheetPresentationController?.prefersGrabberVisible = true
        present(nav, animated: true)
    }

    @objc private func repost(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let clip = current, !social.busy else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let prompt = UIAlertController(title: "Сделать репост в TikTok?", message: "Ролик @\(clip.handle) смогут увидеть ваши друзья в TikTok.", preferredStyle: .alert)
        prompt.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        prompt.addAction(UIAlertAction(title: "Репост", style: .default) { [weak self] _ in
            guard let self, self.current?.id == clip.id else { return }
            self.interact("repost")
        })
        present(prompt, animated: true)
    }

    @objc private func shareClip() {
        guard let link = current?.link else { return }
        shareLink?(link)
    }

    private func menu() -> UIMenu {
        return UIMenu(children: [
            UIAction(title: "Поделиться", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.shareClip() },
            UIAction(title: "Скопировать ссылку", image: UIImage(systemName: "link")) { [weak self] _ in
                if let url = self?.current?.link { UIPasteboard.general.url = url }
            },
            UIAction(title: "Смотреть поверх чатов", image: UIImage(systemName: "pip.enter")) { [weak self] _ in self?.watchInChats() },
            UIAction(title: "Обновить", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.refresh() },
            UIAction(title: "Выйти из TikTok", image: UIImage(systemName: "person.crop.circle.badge.minus"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                self.social.cancel()
                self.followed.removeAll()
                self.liked.removeAll()
                self.countDelta.removeAll()
                self.feed.disconnect()
                self.received()
            },
            UIAction(title: "Открыть в TikTok", image: UIImage(systemName: "safari")) { [weak self] _ in
                if let url = self?.current?.link { self?.present(SFSafariViewController(url: url), animated: true) }
            }
        ])
    }

    private func watchInChats() {
        guard !mini, let window = view.window, current != nil else { return }
        mini = true
        stopBoost()
        player.transform = .identity
        let original = player.convert(player.bounds, to: window)
        window.addSubview(player)
        player.frame = original
        player.layer.cornerRadius = 16
        miniClose.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        miniExpand.frame = CGRect(x: 100, y: 0, width: 44, height: 44)
        handle.frame = CGRect(x: 55, y: 14, width: 34, height: 4)
        handle.isHidden = false
        miniExpand.isHidden = false
        miniClose.isHidden = false
        UIView.animate(withDuration: 0.28) {
            self.player.frame = CGRect(x: window.bounds.width - window.safeAreaInsets.right - 156, y: window.safeAreaInsets.top + 52, width: 144, height: 256)
        }
        openChats?()
    }

    private func restore() {
        mini = false
        miniExpand.isHidden = true
        handle.isHidden = true
        miniClose.isHidden = true
        player.layer.cornerRadius = 0
        displayNode.view.insertSubview(player, aboveSubview: feedHost)
        player.frame = view.bounds
    }

    @objc private func expandMini() { returnToClips?() }

    @objc private func closeMini() {
        restore()
        if !showing { suspend() }
    }
}

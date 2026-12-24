import UIKit
import AccountContext
import TelegramCore
import Display
import AsyncDisplayKit
import SafariServices
import WebKit
import SwiftSignalKit

private final class ClipsOverlayWindow: UIWindow {
    weak var video: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let video, !isHidden, !video.isHidden else { return nil }
        return video.hitTest(video.convert(point, from: self), with: event)
    }
}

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
    private var overlay: ClipsOverlayWindow?
    private var miniOrigin = CGPoint.zero
    private var miniDragging = false
    private let captionScroll = UIScrollView()
    private var expanded = false
    private var likeButton: UIButton?
    private var lastRendered: String?
    private var lastPostId: Int32?
    private var infoBottom: CGFloat = 0
    private var russian = false
    private var horizontal = false
    private var buttons: [UIButton] = []
    private let edgeLoader = UIActivityIndicatorView(style: .medium)
    private let context: AccountContext
    private let speedTag = UILabel()
    private var boosting = false
    private var postedLink: URL?
    private var toast: UILabel?
    private let player = PawlyGramClipsPlayer(frame: .zero)
    private let shade = CAGradientLayer()
    private let tabs = UISegmentedControl(items: ["Для вас", "Нравится"])
    private let rail = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let info = UIView()
    private let avatar = UIImageView()
    private let nameLabel = UILabel()
    private let audience = UILabel()
    private let caption = UILabel()
    private let empty = UIButton(type: .system)
    private let metadata = UILabel()
    private var counters: [UILabel] = []
    private var coverTask: URLSessionDataTask?
    private var avatarTask: URLSessionDataTask?
    private var index = 0
    private var showing = false
    private var mini = false
    private var pendingNext = false
    private var current: PawlyGramClip? { feed.items.indices.contains(index) ? feed.items[index] : nil }
    var openChats: (() -> Void)?

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    func setLanguage(_ language: String) {
        russian = language.lowercased().hasPrefix("ru")
        player.russian = russian
        tabBarItem.title = tr("Клипы", "Clips")
        tabs.setTitle(tr("Для вас", "For you"), forSegmentAt: 0)
        tabs.setTitle(tr("Нравится", "Liked"), forSegmentAt: 1)
        let labels = russian ? ["Нравится", "Комментарии", "Поделиться", "Ещё"] : ["Like", "Comments", "Share", "More"]
        for (i, button) in buttons.enumerated() { button.accessibilityLabel = labels[i] }
        buttons.last?.menu = menu()
        if showing && !mini { render() }
    }

    init(context: AccountContext, language: String) {
        self.context = context
        self.feed = PawlyGramClipsFeed(context: context)
        super.init(navigationBarPresentationData: nil)
        statusBar.statusBarStyle = .White
        setLanguage(language)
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
        feed.postError = { [weak self] in
            guard let self else { return }
            self.notice(self.tr("Не удалось открыть публикацию", "Could not open this post"))
        }
        feed.reactionFailed = { [weak self] in
            guard let self else { return }
            self.notice(self.tr("Telegram не подтвердил реакцию", "Telegram did not confirm the reaction"))
        }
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
        overlay?.isHidden = true
        player.removeFromSuperview()
        NotificationCenter.default.removeObserver(self)
    }

    override func loadDisplayNode() {
        displayNode = ASDisplayNode()
        let root: UIView = displayNode.view
        root.backgroundColor = .black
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

        rail.layer.cornerRadius = 23
        rail.clipsToBounds = true
        root.addSubview(rail)
        for (number, symbol) in ["heart.fill", "bubble.left.fill", "arrowshape.turn.up.right.fill", "ellipsis"].enumerated() {
            let button = UIButton(type: .custom)
            button.tintColor = .white
            button.frame = CGRect(x: 0, y: CGFloat(number * 62), width: 46, height: number == 3 ? 46 : 62)
            let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)))
            icon.contentMode = .scaleAspectFit
            let side = CGFloat([22, 21, 23, 22][number])
            icon.frame = CGRect(x: (46 - side) / 2, y: (number == 3 ? 23 : 21) - side / 2, width: side, height: side)
            button.addSubview(icon)
            if number == 0 {
                likeButton = button
                button.addTarget(self, action: #selector(likeClip), for: .touchUpInside)
            } else if number == 1 {
                button.addTarget(self, action: #selector(comments), for: .touchUpInside)
            } else if number == 2 {
                button.addTarget(self, action: #selector(shareClip), for: .touchUpInside)
            } else {
                button.showsMenuAsPrimaryAction = true
            }
            buttons.append(button)
            rail.contentView.addSubview(button)
            if number < 3 {
                let count = UILabel(frame: CGRect(x: 2, y: 35, width: 42, height: 18))
                count.font = .systemFont(ofSize: 12, weight: .medium)
                count.adjustsFontSizeToFitWidth = true
                count.minimumScaleFactor = 0.78
                count.textColor = .white
                count.textAlignment = .center
                button.addSubview(count)
                counters.append(count)
                let divider = UIView(frame: CGRect(x: 11, y: 61.5, width: 24, height: 0.5))
                divider.backgroundColor = UIColor.white.withAlphaComponent(0.18)
                divider.isUserInteractionEnabled = false
                button.addSubview(divider)
            }
        }
        setLanguage(russian ? "ru" : "en")
        rail.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        rail.layer.borderWidth = 0.5
        root.addSubview(info)
        metadata.font = .systemFont(ofSize: 13)
        metadata.textColor = UIColor.white.withAlphaComponent(0.7)
        info.addSubview(metadata)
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
        empty.tintColor = .white
        empty.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.layer.cornerRadius = 20
        empty.layer.cornerCurve = .continuous
        empty.titleLabel?.numberOfLines = 0
        empty.titleLabel?.textAlignment = .center
        empty.addTarget(self, action: #selector(refresh), for: .touchUpInside)
        root.addSubview(empty)
        edgeLoader.color = .white
        player.addSubview(edgeLoader)
        rail.isHidden = true
        info.isHidden = true
        displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let size = layout.size
        let rect = CGRect(origin: .zero, size: size)
        if !mini { player.frame = rect }
        shade.frame = rect
        let top = max(layout.statusBarHeight ?? 0, layout.safeInsets.top) + 10
        let bottom = size.height - max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom + 58) - 14
        let left = layout.safeInsets.left + 16
        tabs.frame = CGRect(x: (size.width - 218) / 2, y: top, width: 218, height: 42)
        speedTag.frame = CGRect(x: size.width / 2 - 44, y: top + 50, width: 88, height: 32)
        rail.frame = CGRect(x: size.width - layout.safeInsets.right - 58, y: max(top + 46, bottom - 360), width: 46, height: 232)
        empty.frame = CGRect(x: 20, y: size.height / 2 - 60, width: size.width - 40, height: 120)
        edgeLoader.center = CGPoint(x: size.width / 2, y: bottom - 124)
        infoBottom = bottom
        info.frame = CGRect(x: left, y: bottom - 84, width: size.width - left - layout.safeInsets.right - 18, height: 84)
        layoutInfo()
    }

    private func layoutInfo() {
        let w = info.bounds.width
        guard w > 140 else { return }
        let titleWidth = w - 46
        caption.numberOfLines = expanded ? 0 : 2
        let actual = ceil(caption.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height)
        let h = min(expanded ? min(300, infoBottom * 0.45) : 40, actual)
        let y: CGFloat = 0
        let extra: CGFloat = !expanded || metadata.text?.isEmpty != false ? 0 : 24
        let height = y + h + 46 + extra
        info.frame = CGRect(x: info.frame.minX, y: infoBottom - height, width: w, height: height)
        metadata.frame = CGRect(x: 0, y: y+h+50, width: w, height: 18)
        metadata.isHidden = extra == 0
        rail.frame.origin.y = max(tabs.frame.maxY+6, info.frame.minY-rail.frame.height-12)
        avatar.frame = CGRect(x: 0, y: y, width: 36, height: 36)
        nameLabel.frame = CGRect(x: 44, y: y, width: titleWidth, height: 19)
        audience.frame = CGRect(x: 44, y: y + 19, width: titleWidth, height: 16)
        captionScroll.frame = CGRect(x: 0, y: y + 46, width: w, height: h)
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
        let neighbors = [1, 2, -1, -2, -3].compactMap { offset -> PawlyGramClip? in
            let i = index + offset
            return feed.items.indices.contains(i) ? feed.items[i] : nil
        }
        player.prepare(neighbors, session: feed.details)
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
        feed.open(at: index)
        render()
        if let current { feed.refreshPost(current) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        showing = false
        if !mini { suspend() }
    }

    private func suspend() {
        avatarTask?.cancel()
        stopBoost()
        pendingNext = false
        edgeLoader.stopAnimating()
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
        guard (showing || mini) && UIApplication.shared.applicationState != .background else { return }
        if feed.items.isEmpty {
            index = 0
            pendingNext = false
            edgeLoader.stopAnimating()
            setAudio(false)
            render()
            return
        }
        index = min(index, feed.items.count - 1)
        if pendingNext && index + 1 < feed.items.count {
            move(1, automatic: true)
            return
        }
        if pendingNext && !feed.loading {
            pendingNext = false
            edgeLoader.stopAnimating()
            endNotice()
        }
        if current?.id != lastRendered || current?.channelId != lastPostId || info.isHidden {
            render()
        } else {
            preload()
            updateButtons()
        }
    }

    private func endNotice() {
        notice(feed.failed ? tr("Часть публикаций недоступна. Обновите ленту", "Some posts are unavailable. Refresh to retry") : tr("Это все публикации", "You're all caught up"))
    }

    private func render() {
        empty.isHidden = current != nil || feed.loading
        info.isHidden = current == nil
        rail.isHidden = current == nil
        guard let clip = current else {
            player.clear(loading: feed.loading)
            guard !feed.loading else { return }
            let message = feed.failed ? tr("Не удалось загрузить публикации", "Could not load posts") :
                feed.likedOnly ? tr("Пока нет лайков", "No liked posts yet") : tr("Пока нет публикаций", "No posts yet")
            empty.setTitle(message + tr("\nНажмите для обновления", "\nTap to refresh"), for: .normal)
            return
        }
        lastPostId = clip.channelId
        if lastRendered != clip.id {
            stopBoost()
            expanded = false
            lastRendered = clip.id
            let key = clip.link.absoluteString
            coverTask?.cancel()
            if let cover = clip.cover, PawlyGramClipCovers.image(for: key) == nil {
                coverTask = feed.details.dataTask(with: cover) { data, _, _ in
                    guard let data, data.count < 5_000_000, let image = UIImage(data: data) else { return }
                    if let thumbnail = image.preparingThumbnail(of: CGSize(width: 360, height: 480)) {
                        DispatchQueue.main.async {
                            PawlyGramClipCovers.save(thumbnail, for: key)
                            if let source = clip.source { PawlyGramClipCovers.save(thumbnail, for: source.absoluteString) }
                        }
                    }
                }
                coverTask?.resume()
            }
        }
        player.show(clip, session: feed.details)
        preload()
        nameLabel.text = clip.author
        audience.text = clip.followers.map { compact($0) + tr(" подп.", " followers") } ?? "@\(clip.handle)"
        caption.text = clip.caption
        var parts: [String] = []
        if let views = clip.views { parts.append(compact(views) + tr(" просм.", " views")) }
        if let date = clip.posted {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: tr("ru_RU", "en_US"))
            fmt.dateFormat = Calendar.current.isDateInToday(date) ? "'Сегодня в' HH:mm" : "d MMM yyyy 'в' HH:mm"
            if !russian { fmt.dateFormat = "MMM d, yyyy HH:mm" }
            parts.append(fmt.string(from: date))
        }
        metadata.text = parts.joined(separator: "  ·  ")
        layoutInfo()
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
        let scale = value >= 999_500_000 ? 1_000_000_000.0 : value >= 999_500 ? 1_000_000.0 : 1_000.0
        let n = Double(value) / scale
        let digits = String(format: n >= 100 ? "%.0f" : "%.1f", locale: Locale(identifier: "en_US_POSIX"), n)
        return (digits.hasSuffix(".0") ? String(digits.dropLast(2)) : digits) + (scale == 1000 ? "K" : scale == 1_000_000 ? "M" : "B")
    }

    @objc private func tap() {
        if mini { expandMini(); return }
        if expanded { toggleCaption(); return }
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
                miniDragging = gesture.location(in: player).y < 50 || abs(speed.x) >= abs(speed.y) * 0.6
            }
            if miniDragging {
                let x = miniOrigin.x + translation.x
                let y = min(max(safe.minY, miniOrigin.y + translation.y), safe.maxY - player.bounds.height)
                player.frame.origin = CGPoint(x: x, y: y)
                if gesture.state == .ended || gesture.state == .cancelled {
                    if gesture.state == .ended && (player.center.x < safe.minX || player.center.x > safe.maxX) {
                        closeMini()
                        return
                    }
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
        if gesture.state == .began {
            let v = gesture.velocity(in: player)
            horizontal = player.hasSlides && abs(v.x) > abs(v.y)
        }
        if horizontal {
            if gesture.state == .ended {
                let dx = translation.x + gesture.velocity(in: player).x * 0.1
                if abs(dx) > 40 { player.advancePhoto(dx < 0 ? 1 : -1, session: feed.details) }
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
                if dy > 85 && index == 0 { refresh() }
            }
        }
    }

    private func move(_ step: Int, automatic: Bool = false) {
        guard showing || mini, current != nil else { return }
        player.transform = .identity
        let target = index + step
        guard target >= 0 else { return }
        pendingNext = false
        edgeLoader.stopAnimating()
        if target >= feed.items.count {
            feed.open(at: index)
            if feed.loading {
                pendingNext = true
                edgeLoader.center = CGPoint(x: player.bounds.midX, y: mini ? player.bounds.midY : infoBottom - 124)
                edgeLoader.startAnimating()
            } else {
                endNotice()
            }
            return
        }
        index = min(target, feed.items.count - 1)
        if !mini && !automatic && !UIAccessibility.isReduceMotionEnabled {
            player.transform = CGAffineTransform(translationX: 0, y: CGFloat(step) * player.bounds.height)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.player.transform = .identity
            }
        }
        render()
        feed.open(at: index)
    }

    @objc private func refresh() {
        index = 0
        suspend()
        feed.reset(liked: tabs.selectedSegmentIndex == 1, reload: true)
        render()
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
        player.clear(loading: true)
        feed.reset(liked: false, link: url)
        render()
    }

    @objc private func changeTab() {
        index = 0
        suspend()
        feed.reset(liked: tabs.selectedSegmentIndex == 1)
        render()
    }

    private func updateButtons() {
        guard let clip = current, buttons.count == 4 else { return }
        let liked = feed.liked(clip)
        likeButton?.tintColor = liked ? .systemPink : .white
        likeButton?.isSelected = liked
        for button in buttons.prefix(2) {
            button.isEnabled = clip.channelId != nil
            button.alpha = button.isEnabled ? 1 : 0.45
        }
        let values = [clip.counts[0], feed.comments(clip), clip.counts[2]]
        for (i, value) in values.enumerated() {
            counters[i].text = value.map { compact($0) } ?? "–"
            buttons[i].accessibilityValue = counters[i].text
        }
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

    @objc private func likeClip() {
        guard let clip = current else { return }
        feed.toggle(clip)
    }

    @objc private func comments() {
        guard let clip = current, let id = feed.messageId(clip) else { return }
        guard !mini, presentedViewController == nil else { return }
        let comments = PawlyGramClipComments(context: context, postId: id, count: feed.comments(clip) ?? 0, russian: russian)
        comments.updatedCount = { [weak self] total in
            self?.feed.updateComments(id: id, count: total)
        }
        let panel = UINavigationController(rootViewController: comments)
        panel.modalPresentationStyle = .pageSheet
        if let sheet = panel.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
        present(panel, animated: true)
    }

    @objc private func shareClip() {
        guard let link = current?.link else { return }
        shareLink?(link)
    }

    private func menu() -> UIMenu {
        return UIMenu(children: [
            UIAction(title: tr("Поделиться", "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.shareClip() },
            UIAction(title: tr("Скопировать ссылку", "Copy Link"), image: UIImage(systemName: "link")) { [weak self] _ in
                if let url = self?.current?.link { UIPasteboard.general.url = url }
            },
            UIAction(title: tr("Смотреть поверх чатов", "Watch over chats"), image: UIImage(systemName: "pip.enter")) { [weak self] _ in self?.watchInChats() },
            UIAction(title: tr("Обновить", "Refresh"), image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.refresh() },
            UIAction(title: tr("Аккаунт TikTok", "TikTok account"), image: UIImage(systemName: "person.crop.circle")) { [weak self] _ in
                guard let self else { return }
                self.present(UINavigationController(rootViewController: ClipAccountController(store: self.feed.store)), animated: true)
            },
            UIAction(title: tr("Выйти из TikTok", "Sign out of TikTok"), image: UIImage(systemName: "person.crop.circle.badge.minus"), attributes: .destructive) { [weak self] _ in
                self?.feed.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast, completionHandler: {})
            },
            UIAction(title: tr("Открыть в TikTok", "Open in TikTok"), image: UIImage(systemName: "safari")) { [weak self] _ in
                if let url = self?.current?.link { self?.present(SFSafariViewController(url: url), animated: true) }
            }
        ])
    }

    private func watchInChats() {
        guard !mini, let window = view.window, let scene = window.windowScene, current != nil else { return }
        mini = true
        stopBoost()
        player.transform = .identity
        let original = player.convert(player.bounds, to: window)
        let popup = ClipsOverlayWindow(windowScene: scene)
        let host = UIViewController()
        host.view.backgroundColor = .clear
        popup.backgroundColor = .clear
        popup.rootViewController = host
        popup.windowLevel = UIWindow.Level(rawValue: window.windowLevel.rawValue + 1)
        overlay = popup
        popup.video = player
        popup.isHidden = false
        host.view.addSubview(player)
        player.frame = original
        player.layer.cornerRadius = 16
        UIView.animate(withDuration: 0.28) {
            self.player.frame = CGRect(x: window.bounds.width - window.safeAreaInsets.right - 156, y: window.safeAreaInsets.top + 52, width: 144, height: 256)
        }
        openChats?()
    }

    private func restore() {
        mini = false
        overlay?.isHidden = true
        overlay = nil
        player.layer.cornerRadius = 0
        displayNode.view.insertSubview(player, at: 0)
        player.frame = view.bounds
    }

    @objc private func expandMini() { returnToClips?() }

    @objc private func closeMini() {
        restore()
        if !showing { suspend() }
    }
}

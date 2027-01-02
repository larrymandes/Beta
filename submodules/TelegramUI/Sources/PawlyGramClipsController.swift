import UIKit
import AccountContext
import SettingsUI
import StorageUsageScreen
import TelegramCore
import TelegramPresentationData
import TabBarUI
import StoryContainerScreen
import Display
import AsyncDisplayKit
import SafariServices
import Network
import SwiftSignalKit
import AvatarNode
import AppBundle

private final class ClipsOverlayWindow: UIWindow {
    weak var stage: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let stage, !isHidden, !stage.isHidden else { return nil }
        let local = stage.convert(point, from: self)
        guard stage.bounds.contains(local) else { return nil }
        return stage.hitTest(local, with: event)
    }
}

// The message sits beside the action rail. Let touches in the empty part
// of the overlay reach the player, page control and rail underneath.
private final class ClipInfoView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let target = super.hitTest(point, with: event)
        return target === self ? nil : target
    }
}

private final class ClipGestures: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer is UILongPressGestureRecognizer, let root = gestureRecognizer.view,
           !PGVideoLayout.speedEdge(touch.location(in: root), in: root.bounds) { return false }
        var node = touch.view
        while let view = node {
            if view is UIControl { return false }
            node = view.superview
        }
        return true
    }
}

// Keep the native thumb and accessibility actions. Touching the track also
// begins a drag, even when the initial touch is far from the thumb.
private final class ClipSeekSlider: UISlider {
    private var trackingTrack = false

    private func move(to touch: UITouch) {
        let track = trackRect(forBounds: bounds)
        guard track.width > 0 else { return }
        let x = touch.location(in: self).x
        value = Float(min(1, max(0, (x - track.minX) / track.width)))
        sendActions(for: .valueChanged)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let thumb = thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value)
        trackingTrack = !thumb.contains(touch.location(in: self))
        if !trackingTrack, super.beginTracking(touch, with: event) { return true }
        trackingTrack = true
        move(to: touch)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if !trackingTrack { return super.continueTracking(touch, with: event) }
        move(to: touch)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if !trackingTrack { super.endTracking(touch, with: event) }
        trackingTrack = false
    }

    override func cancelTracking(with event: UIEvent?) {
        if !trackingTrack { super.cancelTracking(with: event) }
        trackingTrack = false
    }
}

final class PawlyGramClipsController: ViewController, DarkTabBarContent {
    private enum PanMode {
        case undecided
        case page
        case photo
        case move
        case ignored
    }

    private let feed: PawlyGramClipsFeed
    var takeAudio: ((@escaping (Bool) -> Void) -> Disposable?)?
    private var audioLease: Disposable?
    private var audioGeneration = 0
    private var audioPlayer: PawlyGramClipsPlayer?
    var shareLink: ((URL, @escaping ([EnginePeer.Id]) -> Void) -> Void)?
    private var sharedPeers = Set<EnginePeer.Id>()
    private var viewing = PGViewing()
    private let gestureFilter = ClipGestures()
    private var overlay: ClipsOverlayWindow?
    private var miniOrigin = CGPoint.zero
    private var mini = false
    private let captionScroll = UIScrollView()
    private var expanded = false
    var openProfile: ((EnginePeer) -> Void)?
    private var resetFriends = false
    private let senderPill = UIButton(type: .custom)
    private var sharedPost: (url: URL, message: EngineMessage)?
    private var returningFromMessage = false
    private weak var activeComments: PawlyGramClipComments?
    private let seekPanel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let seekLeft = UILabel()
    private let seekRight = UILabel()
    private let scrubber = ClipSeekSlider(frame: .zero)
    private var lastBurst: TimeInterval = -10
    private var delayedTap: DispatchWorkItem?
    private var sessionActive = false
    private var muted = false
    private var clean = false
    private var zoomOrigin: (anchor: CGPoint, clean: Bool)?
    var setZoomBarHidden: ((Bool) -> Void)?
    private var isClosingMini = false
    private var sourceKey: String?
    private var lastFriendKey: String?
    private var lastWatched: String?
    private var watchTimer: Foundation.Timer?
    private let network = NWPathMonitor()
    private var offline = false
    private var libraryKey: String { PawlyGramClipsSettings.storage(context) }
    private var isFriends: Bool { preferences.showFriends && tabs.selectedSegmentIndex == 1 }
    private var isLiked: Bool { preferences.showLikes && tabs.selectedSegmentIndex == (preferences.showFriends ? 2 : 1) }
    var openFriendMessage: ((EngineMessage) -> Void)?
    var openHistoryClip: ((URL) -> Void)?
    var showClipSettings: (() -> Void)?
    private let senderDisposable = MetaDisposable()
    private var senderMessageId: EngineMessage.Id?
    private var outgoingShare = false
    private var noteExpanded = false
    private var noteCanExpand = false
    private let noteShape = CAShapeLayer()
    private let noteBubble = UIView()
    private let noteScroll = UIScrollView()
    private let noteLabel = UILabel()
    private let noteChevron = UIImageView()
    private var senderPeer: EnginePeer?
    private var pendingOpen: (url: URL, message: EngineMessage?, key: String?)?
    private let senderAvatar = AvatarNode(font: .systemFont(ofSize: 12, weight: .medium))
    private let senderLabel = UILabel()
    private let senderSuffix = UILabel()
    private let senderSupporter = PawlyGramSupportBadge(frame: .zero)
    private var likeIcon: UIImageView?
    private var likeButton: UIButton?
    private var lastRendered: String?
    private var lastPostId: Int32?
    private var infoBottom: CGFloat = 0
    private var russian = false
    private var preferences: PawlyGramClipsSettings
    private var icons: [UIImageView] = []
    private var dividers: [UIView] = []
    private var buttons: [UIButton] = []
    private let context: AccountContext
    private let speedTag = UILabel()
    private var boosting = false
    private var toast: UIView?
    private var hasOpened = false
    private var lastSwitchTime: CFTimeInterval = 0
    private let seenToggle = UISwitch()
    private let seenLabel = UILabel()
    private let seenRow = UIStackView()
    private var topExclusion: CGFloat = 0
    private var bottomExclusion: CGFloat = 0
    private let stage = UIView()
    private var players: [PawlyGramClipsPlayer] = []
    private var slotClips: [String?] = [nil, nil, nil]
    private var stageLoading = false
    private var pagingOffset: CGFloat = 0
    private var pagingAnimator: UIViewPropertyAnimator?
    private var pagingAnimationID = 0
    private var panMode: PanMode = .undecided
    private var panStartLocation = CGPoint.zero
    private var panBaseOffset: CGFloat = 0
    private var panRaw: CGFloat = 0
    private var pullRaw: CGFloat = 0
    private var refreshing = false
    private let refreshPill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let refreshIcon = UIImageView(image: UIImage(systemName: "arrow.down"))
    private let refreshSpinner = UIActivityIndicatorView(style: .medium)
    private let refreshLabel = UILabel()
    private let edgeLoader = UIActivityIndicatorView(style: .medium)
    private let shade = CAGradientLayer()
    private let gallery = PGGallery()
    private let reviewBar = PGReviewBar(material: .systemMaterialDark)
    private let tabGlass = UIVisualEffectView()
    private var requestedScope: PGRanker.Scope?
    private weak var selectionGrid: PGClipSelectionGrid?
    private let scopeButton = UIButton(type: .system)
    private var soundIcon: (String, UIImage)?
    private var soundTask: URLSessionDataTask?
    private var suggestionVisible = false
    private let tabs = UISegmentedControl(items: ["Для вас", "Нравится"])
    private let rail = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let info = ClipInfoView()
    private let avatar = UIImageView()
    private let nameLabel = UILabel()
    private let verifiedIcon = UIImageView()
    // TikTok verification always uses the blue version of the Telegram glyph,
    // independent of the current chat accent.
    static let blueCheck: UIImage? = {
        guard let background = UIImage(bundleImageName: "Chat List/PeerVerifiedIconBackground"),
              let check = UIImage(bundleImageName: "Chat List/PeerVerifiedIconForeground") else { return nil }
        let size = CGSize(width: 16, height: 16)
        let rect = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size).image { _ in
            background.withTintColor(UIColor(red: 0.1, green: 0.6, blue: 1, alpha: 1), renderingMode: .alwaysOriginal).draw(in: rect)
            check.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: rect)
        }
    }()
    private let audience = UILabel()
    private let caption = UILabel()
    private let empty = UIButton(type: .system)
    private let statusPanel = PGClipStatusPanel(frame: .zero)
    private let metadata = UILabel()
    private var counters: [UILabel] = []
    private var coverTask: URLSessionDataTask?
    private var avatarTask: URLSessionDataTask?
    private var index = 0
    private var showing = false
    private var pendingStep = 0
    private var current: PawlyGramClip? { feed.items.indices.contains(index) ? feed.items[index] : nil }
    private var currentPlayer: PawlyGramClipsPlayer { players[1] }
    var openChats: (() -> Void)?
    private let storyOpening = MetaDisposable()
    var updateTabs: (() -> Void)?
    var openBotLink: ((String) -> Void)?
    var returnToClips: (() -> Void)?

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    func setLanguage(_ language: String) {
        russian = language.lowercased().hasPrefix("ru")
        feed.recommendations.language = russian ? 1 : (language.lowercased().hasPrefix("uk") ? 3 : 2)
        for player in players { player.russian = russian }
        tabBarItem.title = tr("Клипы", "Clips")
        rebuildTabs()
        let labels = russian ? ["Нравится", "Комментарии", "Поделиться", "Ещё"] : ["Like", "Comments", "Share", "More"]
        for (i, button) in buttons.enumerated() { button.accessibilityLabel = labels[i] }
        buttons.last?.menu = menu()
        if refreshPill.superview != nil { updateRefreshIndicator() }
        if info.superview != nil {
            updateSenderPresentation()
            layoutInfo()
        }
        if showing && !mini { render() }
    }

    init(context: AccountContext, language: String) {
        self.context = context
        self.preferences = PawlyGramClipsSettings(context: context)
        self.feed = PawlyGramClipsFeed(context: context)
        super.init(navigationBarPresentationData: nil)
        muted = preferences.startMuted
        NotificationCenter.default.addObserver(self, selector: #selector(supportersChanged), name: PawlyGramSupporters.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(libraryAction(_:)), name: PawlyGramClipsSettings.actionNotification, object: nil)
        network.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self else { return }
                let wasOffline = self.offline
                self.offline = path.status == .unsatisfied
                if wasOffline != self.offline || self.showing {
                    let type = self.offline ? "нет связи" : path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.cellular) ? "мобильная" : "другая"
                    self.feed.recommendations.monitor.log.add("Сеть · \(type) · экономия \(path.isConstrained)")
                }
                guard self.showing || self.mini, self.feed.hasAccess else { return }
                if self.offline {
                    self.notice(self.tr("Нет подключения", "Offline"), symbol: "wifi.slash")
                } else if wasOffline {
                    if self.feed.isSelection && (self.selectionGrid != nil || self.current == nil) {
                        // A normal pull-to-refresh would leave the selected topic.
                        self.feed.resumeAfterNetwork(at: self.index)
                    } else if self.current == nil && !self.feed.anchored { self.refresh() }
                    else if self.current != nil && self.currentPlayer.needsRetry { self.retryCurrentClip() }
                    else { self.feed.resumeAfterNetwork(at: self.index) }
                }
            }
        }
        network.start(queue: DispatchQueue(label: "PawlyGram.Connectivity"))
        statusBar.statusBarStyle = .White
        setLanguage(language)
        let icon = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { _ in
            PawlyGramClipsSettings.drawClipsGlyph(.black)
        }.withRenderingMode(.alwaysTemplate)
        tabBarItem.image = icon
        tabBarItem.selectedImage = icon
        feed.stopped = { [weak self] in
            guard let self, self.players.count == 3 else { return }
            self.coverTask?.cancel()
            self.gallery.cancel()
            self.activeComments?.navigationController?.dismiss(animated: false)
            if self.mini { self.closeMini() }
            self.resetStage()
            self.clearSender()
        }
        feed.changed = { [weak self] in self?.received() }
        feed.recoveryFailed = { [weak self] url in
            guard let self, self.players.count == 3, let clip = self.current, (clip.source ?? clip.link) == url else { return }
            self.currentPlayer.recoveryFailed()
        }
        feed.postError = { [weak self] in
            guard let self else { return }
            guard !self.feed.anchored else { return }
            self.clearSender()
            self.sourceKey = nil
            self.sharedPost = nil
            self.notice(self.tr("Не удалось открыть публикацию", "Could not open this post"))
        }
        feed.reactionFailed = { [weak self] channel, status in
            guard let self else { return }
            switch status {
            case .applied:
                return
            case .restricted:
                self.notice(channel
                    ? self.tr("Telegram не разрешил реакцию на пост канала", "Telegram blocked the reaction on the channel post")
                    : self.tr("Telegram не разрешил реакцию в чате", "Telegram blocked the reaction in this chat"))
            case .limited:
                self.notice(channel
                    ? self.tr("Лимит реакций в канале", "Channel reaction limit reached")
                    : self.tr("Лимит реакций в чате", "Chat reaction limit reached"))
            case .uncertain:
                self.notice(channel
                    ? self.tr("Нет ответа. Проверьте реакцию в канале", "No response. Check the channel reaction")
                    : self.tr("Нет ответа. Проверьте реакцию в чате", "No response. Check the chat reaction"))
            case .unavailable, .failed:
                self.notice(channel
                    ? self.tr("Не удалось изменить реакцию в канале", "Couldn’t update the channel reaction")
                    : self.tr("Не удалось изменить реакцию в чате", "Couldn’t update the chat reaction"))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning), name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.hasOpened, UIApplication.shared.applicationState != .background else { return }
            if self.preferences.clipsTab { self.feed.warmStartup(self.preferences) }
        }
    }

    required init(coder: NSCoder) { fatalError() }

    private func setAudio(_ active: Bool) {
        if active {
            guard !muted else { return }
            guard audioLease == nil else { return }
            let generation = audioGeneration
            audioLease = takeAudio? { [weak self] allowed in
                guard let self, generation == self.audioGeneration else { return }
                self.sessionActive = allowed
                self.audioPlayer?.audible = allowed && !self.muted
                if allowed { self.audioPlayer?.resumeIfExpected() }
            }
        } else {
            sessionActive = false
            audioGeneration += 1
            audioLease?.dispose()
            audioLease = nil
            audioPlayer?.audible = false
        }
    }

    private func audioChanged(_ player: PawlyGramClipsPlayer, _ active: Bool) {
        if active {
            if audioPlayer !== player {
                audioPlayer?.audible = false
                audioPlayer = player
            }
            setAudio(true)
        } else if audioPlayer === player {
            audioPlayer?.audible = false
            audioPlayer = nil
            setAudio(false)
        }
    }

    deinit {
        storyOpening.dispose()
        audioLease?.dispose()
        network.cancel()
        watchTimer?.invalidate()
        senderDisposable.dispose()
        gallery.cancel()
        avatarTask?.cancel()
        coverTask?.cancel()
        overlay?.isHidden = true
        stage.removeFromSuperview()
        NotificationCenter.default.removeObserver(self)
    }

    override func loadDisplayNode() {
        displayNode = ASDisplayNode()
        let root: UIView = displayNode.view
        root.overrideUserInterfaceStyle = .dark
        root.backgroundColor = .black
        stage.backgroundColor = .black
        stage.clipsToBounds = true
        stage.isMultipleTouchEnabled = true
        root.addSubview(stage)
        for _ in 0..<3 {
            let player = PawlyGramClipsPlayer(frame: .zero)
            player.russian = russian
            player.audioNeeded = { [weak self, weak player] active in
                guard let self, let player else { return }
                self.audioChanged(player, active)
            }
            player.streamFailed = { [weak self, weak player] url in
                guard let self, self.currentPlayer === player, let clip = self.current, clip.media == url else { return false }
                return self.feed.retry(clip, automatic: true)
            }
            player.log = { [weak self] in self?.feed.recommendations.monitor.log.add($0) }
            player.audioStreamFound = { [weak self] item, url in
                guard let self, self.current?.id == item.id else { return }
                self.feed.useAudioStream(item, url: url)
            }
            player.onPhotoScrub = { [weak self] in
                self?.cancelTaps()
                self?.cancelPendingStep()
            }
            player.playbackFailed = { [weak self] in
                self?.retryCurrentClip()
            }
            stage.addSubview(player)
            players.append(player)
        }
        players[0].setCurrent(false)
        players[1].setCurrent(true)
        players[2].setCurrent(false)
        edgeLoader.color = .white
        stage.addSubview(edgeLoader)
        shade.colors = [UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.82).cgColor]
        shade.locations = [0, 0.17, 0.69, 1]
        root.layer.addSublayer(shade)
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(singleTap(_:)))
        let dragGesture = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        dragGesture.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchMedia(_:)))
        pinch.delegate = gestureFilter
        root.addGestureRecognizer(pinch)
        for gesture in [tapGesture as UIGestureRecognizer, dragGesture] {
            gesture.delegate = gestureFilter
            stage.addGestureRecognizer(gesture)
        }
        let boost = UILongPressGestureRecognizer(target: self, action: #selector(boostSpeed(_:)))
        boost.minimumPressDuration = 0.32
        boost.delegate = gestureFilter
        // Also receive holds through the non-interactive parts of the caption overlay.
        root.addGestureRecognizer(boost)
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
        let repeatTap = UITapGestureRecognizer(target: self, action: #selector(repeatTab(_:)))
        repeatTap.cancelsTouchesInView = false
        tabs.addGestureRecognizer(repeatTap)
        tabs.overrideUserInterfaceStyle = .dark
        tabs.selectedSegmentIndex = 0
        applyMaterials()
        tabGlass.overrideUserInterfaceStyle = .dark
        tabGlass.isUserInteractionEnabled = false
        tabGlass.layer.cornerRadius = 21
        tabGlass.clipsToBounds = true
        root.addSubview(tabGlass)
        scopeButton.backgroundColor = UIColor(white: 0.1, alpha: 0.78)
        scopeButton.layer.cornerRadius = 17
        scopeButton.isHidden = true
        scopeButton.setTitleColor(.white, for: .normal)
        scopeButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        scopeButton.titleLabel?.lineBreakMode = .byTruncatingMiddle
        scopeButton.addTarget(self, action: #selector(clearScope), for: .touchUpInside)
        root.addSubview(scopeButton)
        tabs.backgroundColor = .clear
        tabs.selectedSegmentTintColor = UIColor.white.withAlphaComponent(0.24)
        tabs.setTitleTextAttributes([.foregroundColor: UIColor.white.withAlphaComponent(0.78), .font: UIFont.systemFont(ofSize: 15, weight: .medium)], for: .normal)
        tabs.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 15, weight: .semibold)], for: .selected)
        tabs.layer.cornerRadius = 21
        tabs.layer.masksToBounds = true
        root.addSubview(tabs)
        reviewBar.context = context
        reviewBar.editor.log = { [weak self] in self?.feed.recommendations.monitor.log.add($0) }
        reviewBar.pick = { [weak self] picker in
            let sheet = UINavigationController(rootViewController: picker)
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            sheet.sheetPresentationController?.prefersGrabberVisible = true
            self?.present(sheet, animated: true)
        }
        reviewBar.notice = { [weak self] text in self?.notice(text) }
        reviewBar.done = { [weak self] from, next in
            guard let self, self.showing, self.feed.permitted, let clip = self.current else { return }
            if from.batch {
                guard self.feed.submission(clip)?.key == from.key else { return }
                self.handleEdgeSwipe(1)
                return
            }
            guard self.feed.sender(clip)?.id == from.source.id else { return }
            if self.preferences.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if let next {
                self.openPost(next.link, message: next.source, key: PawlyGramClipsFeed.friendKey(next.source.id))
            } else {
                self.notice(self.tr("Больше нет заявок на проверку", "Review queue finished"), symbol: "checkmark.circle")
            }
        }
        root.addSubview(reviewBar)

        refreshPill.isHidden = true
        refreshPill.clipsToBounds = true
        refreshPill.layer.cornerRadius = 18
        refreshPill.layer.cornerCurve = .continuous
        refreshPill.isUserInteractionEnabled = false
        refreshIcon.tintColor = .white
        refreshIcon.contentMode = .scaleAspectFit
        refreshSpinner.color = .white
        refreshSpinner.hidesWhenStopped = true
        refreshLabel.textColor = .white
        refreshLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        refreshLabel.numberOfLines = 1
        refreshPill.contentView.addSubview(refreshIcon)
        refreshPill.contentView.addSubview(refreshSpinner)
        refreshPill.contentView.addSubview(refreshLabel)
        root.addSubview(refreshPill)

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
            icons.append(icon)
            if number == 0 {
                likeIcon = icon
                likeButton = button
                button.addTarget(self, action: #selector(likeClip), for: .touchUpInside)
            } else if number == 1 {
                button.addTarget(self, action: #selector(comments), for: .touchUpInside)
            } else if number == 2 {
                button.addTarget(self, action: #selector(shareClip), for: .touchUpInside)
            } else {
                button.showsMenuAsPrimaryAction = true
                if #available(iOS 16.0, *) { button.preferredMenuElementOrder = .fixed }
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
                dividers.append(divider)
            }
        }
        for button in buttons { button.isUserInteractionEnabled = true }
        layoutActions()
        setLanguage(russian ? "ru" : "en")
        rail.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        rail.layer.borderWidth = 0.5
        root.addSubview(info)
        metadata.font = .systemFont(ofSize: 13)
        metadata.adjustsFontSizeToFitWidth = true
        metadata.minimumScaleFactor = 0.8
        metadata.textColor = UIColor.white.withAlphaComponent(0.7)
        info.addSubview(metadata)
        for label in [nameLabel, audience, caption] {
            label.textColor = .white
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            info.addSubview(label)
        }
        verifiedIcon.contentMode = .scaleAspectFit
        info.addSubview(verifiedIcon)
        captionScroll.contentInsetAdjustmentBehavior = .never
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
        senderAvatar.view.isUserInteractionEnabled = false
        senderAvatar.view.isHidden = true
        senderPill.backgroundColor = .white
        senderPill.layer.cornerRadius = 14
        senderPill.addTarget(self, action: #selector(jumpToFriend), for: .touchUpInside)
        info.addSubview(senderPill)
        senderLabel.textColor = .black
        senderLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        senderLabel.isHidden = true
        senderPill.addSubview(senderAvatar.view)
        senderPill.addSubview(senderLabel)
        senderSuffix.font = senderLabel.font
        senderSuffix.textColor = .black
        senderPill.addSubview(senderSuffix)
        senderPill.addSubview(senderSupporter)
        noteBubble.layer.insertSublayer(noteShape, at: 0)
        noteBubble.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(toggleSharedNote)))
        noteBubble.isAccessibilityElement = true
        noteBubble.accessibilityTraits = .button
        noteScroll.contentInsetAdjustmentBehavior = .never
        noteScroll.alwaysBounceVertical = false
        noteLabel.font = .systemFont(ofSize: 15)
        noteLabel.lineBreakMode = .byTruncatingTail
        noteScroll.addSubview(noteLabel)
        noteBubble.addSubview(noteScroll)
        noteChevron.contentMode = .scaleAspectFit
        noteBubble.addSubview(noteChevron)
        info.addSubview(noteBubble)
        empty.tintColor = .white
        empty.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.layer.cornerRadius = 20
        empty.layer.cornerCurve = .continuous
        empty.titleLabel?.numberOfLines = 0
        empty.titleLabel?.textAlignment = .center
        empty.addTarget(self, action: #selector(emptyTapped), for: .touchUpInside)
        root.addSubview(empty)
        seenRow.axis = .horizontal
        seenRow.spacing = 12
        seenRow.alignment = .center
        seenRow.isHidden = true
        seenLabel.font = .systemFont(ofSize: 15, weight: .medium)
        seenLabel.textColor = .white
        seenLabel.numberOfLines = 2
        seenToggle.addTarget(self, action: #selector(includeWatched), for: .valueChanged)
        seenRow.addArrangedSubview(seenLabel)
        seenRow.addArrangedSubview(seenToggle)
        root.addSubview(seenRow)
        seekPanel.clipsToBounds = true
        seekPanel.layer.cornerRadius = 20
        seekPanel.isHidden = true
        root.addSubview(seekPanel)
        for label in [seekLeft, seekRight] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.textColor = .white
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            seekPanel.contentView.addSubview(label)
        }
        scrubber.semanticContentAttribute = .forceLeftToRight
        scrubber.minimumTrackTintColor = .white
        scrubber.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.35)
        scrubber.isContinuous = true
        scrubber.accessibilityLabel = tr("Перемотка", "Seek")
        scrubber.addTarget(self, action: #selector(sliderChanged), for: [.valueChanged, .touchUpInside, .touchUpOutside])
        seekPanel.contentView.addSubview(scrubber)
        rail.isHidden = true
        info.isHidden = true
        statusPanel.action = { [weak self] in
            guard let self else { return }
            if self.feed.hasAccess { self.emptyTapped() }
            else { self.openBotLink?("https://t.me/pawlygrambot?start=rules") }
        }
        statusPanel.retry = { [weak self] in
            guard let self else { return }
            if self.feed.hasAccess { self.feed.checkControl(force: true) }
            else { self.checkClipAccess(explicit: true) }
        }
        statusPanel.external = { [weak self] in
            guard let self else { return }
            guard let link = self.pendingOpen?.url else {
                if !self.feed.hasAccess { presentPawlyGramCommentCleanup(context: self.context, from: self) }
                return
            }
            self.pendingOpen = nil
            self.render()
            UIApplication.shared.open(link)
        }
        root.addSubview(statusPanel)
        displayNodeDidLoad()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let size = layout.size
        let rect = CGRect(origin: .zero, size: size)
        if zoomOrigin != nil && rect.size != stage.bounds.size { endZoom(animated: false) }
        let sameViewport = stage.bounds.size == size
        if !mini { stage.frame = rect }
        shade.frame = rect
        topExclusion = max(layout.statusBarHeight ?? 0, layout.safeInsets.top, view.window?.safeAreaInsets.top ?? 0)
        let top = topExclusion + 10
        // TabBarController already supplies the full distance to the top of
        // its floating bar, including the home indicator's clearance.
        let reported = max(layout.intrinsicInsets.bottom, layout.safeInsets.bottom)
        let safeBottom = max(view.window?.safeAreaInsets.bottom ?? 0, layout.safeInsets.bottom)
        if size.height > size.width && size.width < 600 && reported <= safeBottom {
            // The transient layout during a tab re-selection may omit the
            // bar entirely. Keep the last measured inset for this viewport.
            if !sameViewport || bottomExclusion <= safeBottom { bottomExclusion = safeBottom + 49 }
        } else {
            bottomExclusion = reported
        }
        let bottom = size.height - bottomExclusion - 14
        statusPanel.frame = CGRect(x: 0, y: topExclusion, width: size.width, height: max(0, bottom - topExclusion))
        let left = layout.safeInsets.left + 16
        let tabWidth = min(size.width - 30, tabs.numberOfSegments == 3 ? 312 : 218)
        tabs.frame = CGRect(x: (size.width - tabWidth) / 2, y: top, width: tabWidth, height: 42)
        tabGlass.frame = tabs.frame
        scopeButton.frame = CGRect(x: tabs.frame.minX, y: tabs.frame.maxY + 8, width: tabWidth, height: 34)
        let reviewWidth = min(390, max(0, size.width - 24))
        reviewBar.frame = CGRect(x: (size.width - reviewWidth) / 2, y: tabs.frame.maxY + 9, width: reviewWidth, height: 44)
        layoutSlots()
        speedTag.frame = CGRect(x: size.width / 2 - 44, y: top + 50, width: 88, height: 32)
        rail.frame.origin.x = size.width - layout.safeInsets.right - 58
        let emptyHeight = min(size.height * 0.62, 320)
        empty.frame = CGRect(x: 20, y: (size.height - emptyHeight) / 2, width: size.width - 40, height: emptyHeight)
        let rowWidth = min(300, max(0, size.width - 44))
        seenRow.frame = CGRect(x: (size.width - rowWidth) / 2, y: size.height / 2 + 54, width: rowWidth, height: 44)
        infoBottom = bottom
        edgeLoader.center = edgeLoaderCenter()
        info.frame = CGRect(x: left, y: bottom - 84, width: size.width - left - layout.safeInsets.right - 18, height: 84)
        layoutInfo()
        layoutRefreshIndicator()
    }

    private func edgeLoaderCenter() -> CGPoint {
        let bounds = stage.bounds
        return CGPoint(x: bounds.midX, y: mini ? bounds.midY : (pendingStep < 0 ? tabs.frame.maxY + 36 : infoBottom - 124))
    }

    private func applyMaterials() {
        let translucent = !UIAccessibility.isReduceTransparencyEnabled
        let solid = UIColor(white: 0.125, alpha: 1)
        if preferences.glassTabs && translucent {
            tabGlass.backgroundColor = .clear
            if #available(iOS 26.0, *) {
                tabGlass.effect = UIGlassEffect(style: .regular)
            } else {
                tabGlass.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
                tabGlass.layer.borderWidth = 0.5
                tabGlass.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
            }
        } else {
            tabGlass.effect = nil
            tabGlass.layer.borderWidth = 0
            tabGlass.backgroundColor = solid
        }
        rail.overrideUserInterfaceStyle = .dark
        rail.effect = preferences.glassActions && translucent ? UIBlurEffect(style: .systemUltraThinMaterialDark) : nil
        rail.backgroundColor = rail.effect == nil ? solid : .clear
    }

    private func layoutVideo() {
        let inset = mini || clean ? UIEdgeInsets.zero : UIEdgeInsets(top: topExclusion, left: 0, bottom: bottomExclusion, right: 0)
        for player in players {
            player.fitInsets = inset
            player.fillPortrait = !preferences.fitVideo
        }
    }

    private func layoutSlots() {
        layoutVideo()
        let bounds = stage.bounds
        let height = bounds.height
        for (i, player) in players.enumerated() {
            player.frame = CGRect(x: 0, y: pagingOffset + CGFloat(i - 1) * height, width: bounds.width, height: height)
        }
        edgeLoader.center = edgeLoaderCenter()
    }

    private func layoutActions() {
        layoutVideo()
        tabs.isHidden = clean || tabs.numberOfSegments < 2
        tabGlass.isHidden = tabs.isHidden
        var offset: CGFloat = 0
        for (i, button) in buttons.enumerated() {
            button.isHidden = (i == 0 && !preferences.showLikes) || (i == 1 && hideCommentAction)
            if button.isHidden { continue }
            let showsValue = i < counters.count && preferences.showCounts
            let height: CGFloat = showsValue ? 62 : 46
            button.frame = CGRect(x: 0, y: offset, width: 46, height: height)
            icons[i].center = CGPoint(x: 23, y: showsValue ? 21 : 23)
            if i < counters.count {
                counters[i].isHidden = !showsValue
                dividers[i].frame.origin.y = height - 0.5
            }
            offset += height
        }
        rail.frame.size = CGSize(width: 46, height: offset)
    }

    private var senderVisible: Bool {
        senderMessageId != nil && senderPeer != nil && (index == 0 || feed.friends)
    }

    @objc private func supportersChanged() {
        guard senderVisible else { return }
        updateSenderPresentation()
        layoutInfo()
    }

    private func updateSenderPresentation() {
        let theme = defaultDarkColorPresentationTheme
        let peer = senderVisible ? senderPeer : nil
        senderAvatar.frame = CGRect(x: 2, y: 2, width: 24, height: 24)
        senderAvatar.setPeer(context: context, theme: theme, peer: peer, displayDimensions: CGSize(width: 24, height: 24))
        let supporter = senderSupporter.configure(peer?.id, russian: russian)
        senderSuffix.text = nil
        guard let peer else { senderLabel.text = nil; return }
        let title = peer.compactDisplayTitle
        let suffix = tr(" поделился с вами", " shared with you")
        if outgoingShare {
            senderLabel.text = tr("Вы поделились с ", "You shared with ") + title
        } else {
            senderLabel.text = title
            senderSuffix.text = suffix
        }
        let badgeText = supporter ? tr(", поддержал PawlyGram", ", PawlyGram supporter") : ""
        senderPill.accessibilityLabel = (senderLabel.text ?? "") + (senderSuffix.text ?? "") + badgeText
        senderPill.accessibilityHint = preferences.prepareReply ? tr("Ответить в чате", "Reply in chat") : tr("Перейти к сообщению", "Go to message")
        noteShape.fillColor = (outgoingShare ? UIColor(red: 0.06, green: 0.43, blue: 0.86, alpha: 0.97) : UIColor.white.withAlphaComponent(0.96)).cgColor
        noteLabel.textColor = outgoingShare ? .white : .black
        noteChevron.tintColor = noteLabel.textColor.withAlphaComponent(0.65)
    }

    private func setSender(_ message: EngineMessage?) {
        let source: EngineMessage? = message.flatMap { $0.id.peerId == context.account.peerId ? nil : $0 }
        guard senderMessageId != source?.id else { return }
        senderDisposable.set(nil)
        senderMessageId = source?.id
        senderPeer = nil
        noteLabel.text = nil
        noteExpanded = false
        noteScroll.contentOffset = .zero
        if let source {
            outgoingShare = source.author?.id == context.account.peerId || !source.effectivelyIncoming(context.account.peerId)
            let id = outgoingShare ? source.id.peerId : (source.author?.id ?? source.id.peerId)
            senderPeer = source.enginePeers[id] ?? (source.author?.id == id ? source.author : nil)
            noteLabel.text = preferences.showShareNotes ? PawlyGramClip.shareNote(in: source.text) : nil
            if senderPeer == nil {
                let messageId = source.id
                senderDisposable.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: id))
                |> deliverOnMainQueue).start(next: { [weak self] peer in
                    guard let self, self.senderMessageId == messageId else { return }
                    self.senderPeer = peer
                    self.updateSenderPresentation()
                    self.layoutInfo()
                }))
            }
        }
        updateSenderPresentation()
        layoutInfo()
    }

    private func clearSender() {
        setSender(nil)
    }

    @objc private func toggleSharedNote() {
        guard noteCanExpand else { jumpToFriend(); return }
        noteExpanded.toggle()
        expanded = false
        noteScroll.contentOffset = .zero
        layoutInfo()
    }

    private func layoutSender(width: CGFloat, maxHeight: CGFloat) -> CGFloat {
        senderPill.isHidden = !senderVisible
        senderLabel.isHidden = !senderVisible
        senderAvatar.view.isHidden = !senderVisible
        noteBubble.isHidden = !senderVisible || noteLabel.text == nil
        guard senderVisible else { return 0 }
        let badgeWidth: CGFloat = senderSupporter.isHidden ? 0 : 19
        let headerTextWidth = max(0, width - 43 - badgeWidth)
        let suffixWidth = min(max(0, ceil(senderSuffix.intrinsicContentSize.width)), max(0, headerTextWidth - 44))
        let nameWidth = min(ceil(senderLabel.intrinsicContentSize.width), headerTextWidth - suffixWidth)
        let headerWidth = min(width, nameWidth + badgeWidth + suffixWidth + 43)
        senderPill.frame = CGRect(x: 0, y: 0, width: headerWidth, height: 28)
        senderLabel.frame = CGRect(x: 31, y: 0, width: nameWidth, height: 28)
        senderSupporter.frame = CGRect(x: senderLabel.frame.maxX + 3, y: 6, width: 16, height: 16)
        senderSuffix.frame = CGRect(x: senderLabel.frame.maxX + badgeWidth, y: 0, width: suffixWidth, height: 28)
        guard !noteBubble.isHidden else { return 36 }

        let available = max(40, min(width, 340) - 24)
        let twoLines = ceil(noteLabel.font.lineHeight * 2)
        noteLabel.numberOfLines = 0
        let size = noteLabel.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        noteCanExpand = ceil(size.height) > twoLines + 1
        let noteTextWidth = noteCanExpand ? available - 20 : min(available, max(14, ceil(size.width)))
        noteLabel.numberOfLines = noteExpanded ? 0 : 2
        let fullHeight = ceil(noteLabel.sizeThatFits(CGSize(width: noteTextWidth, height: .greatestFiniteMagnitude)).height)
        let textHeight = min(fullHeight, noteExpanded ? max(40, min(164, maxHeight - 54)) : twoLines)
        let bubbleWidth = noteTextWidth + (noteCanExpand ? 44 : 24)
        noteBubble.frame = CGRect(x: 0, y: 32, width: bubbleWidth, height: textHeight + 14)
        let h = noteBubble.bounds.height
        let r = min(16, h / 2)
        let path = UIBezierPath(roundedRect: noteBubble.bounds, cornerRadius: r)
        // The small tail joins the same fill as the body so there is no seam.
        path.move(to: CGPoint(x: 0, y: h - r))
        path.addLine(to: CGPoint(x: r, y: h - 4))
        path.addCurve(to: CGPoint(x: -5, y: h), controlPoint1: CGPoint(x: 6, y: h - 5), controlPoint2: CGPoint(x: 6, y: h))
        path.addQuadCurve(to: CGPoint(x: 0, y: h - r), controlPoint: CGPoint(x: 1, y: h - 4))
        path.close()
        if outgoingShare { path.apply(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: bubbleWidth, ty: 0)) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        noteShape.frame = noteBubble.bounds
        noteShape.path = path.cgPath
        CATransaction.commit()
        noteScroll.frame = CGRect(x: 12, y: 7, width: noteTextWidth, height: textHeight)
        noteLabel.frame = CGRect(x: 0, y: 0, width: noteTextWidth, height: fullHeight)
        noteScroll.contentSize = noteLabel.bounds.size
        noteScroll.isScrollEnabled = noteExpanded && fullHeight > textHeight
        if !noteExpanded { noteScroll.contentOffset = .zero }
        noteChevron.isHidden = !noteCanExpand
        noteChevron.image = UIImage(systemName: noteExpanded ? "chevron.up" : "chevron.down")
        noteChevron.frame = CGRect(x: bubbleWidth - 23, y: noteBubble.bounds.height - 23, width: 13, height: 13)
        noteBubble.accessibilityLabel = noteLabel.text
        noteBubble.accessibilityHint = noteCanExpand ? (noteExpanded ? tr("Свернуть", "Collapse") : tr("Развернуть", "Expand")) : senderPill.accessibilityHint
        return noteBubble.frame.maxY + 9
    }

    private func layoutInfo() {
        let w = info.bounds.width
        guard w > 140 else { return }
        let reserved = tabs.frame.maxY + rail.frame.height + 70
        let seek = preferences.scrub && !mini && !clean && players.count == 3 && currentPlayer.isPausedVideo && currentPlayer.progress != nil
        seekPanel.isHidden = !seek
        if seek {
            if pagingOffset == 0 && pagingAnimator == nil { seekPanel.alpha = 1 }
            seekPanel.frame = CGRect(x: info.frame.minX, y: infoBottom - 40, width: w, height: 40)
            seekLeft.frame = CGRect(x: 4, y: 0, width: 48, height: 40)
            seekRight.frame = CGRect(x: w - 52, y: 0, width: 48, height: 40)
            scrubber.frame = CGRect(x: 56, y: 0, width: w - 112, height: 40)
        }
        let available = infoBottom - tabs.frame.maxY - (seek ? 50 : 0)
        let senderHeight = layoutSender(width: w - 52, maxHeight: available - 135)
        let detailsWidth = available < rail.frame.height + 135 ? w - 52 : w
        let titleWidth = detailsWidth - 46
        caption.numberOfLines = expanded ? 0 : 2
        let hasCaption = caption.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let actual = hasCaption ? ceil(caption.sizeThatFits(CGSize(width: detailsWidth, height: .greatestFiniteMagnitude)).height) : 0
        let h = min(expanded ? min(300, max(64, infoBottom - reserved - 28)) : 40, actual)
        let extra: CGFloat = (expanded || !hasCaption) && metadata.text?.isEmpty == false ? 24 : 0
        let height = senderHeight + h + 46 + extra
        info.frame = CGRect(x: info.frame.minX, y: infoBottom - height - (seek ? 50 : 0), width: w, height: height)
        let fade = Double(max(0.25, min(0.83, info.frame.minY / max(shade.bounds.height, 1))))
        shade.colors = [UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor,
                        UIColor.black.withAlphaComponent(expanded ? 0.72 : 0).cgColor,
                        UIColor.black.withAlphaComponent(expanded ? 0.96 : 0.82).cgColor]
        shade.locations = expanded ? [0, NSNumber(value: max(0.16, fade - 0.19)), NSNumber(value: fade), 1] : [0, 0.17, 0.69, 1]
        info.alpha = min(info.alpha, 1)
        let authorY = senderHeight
        for player in players { player.dotCenterY = max(tabs.frame.maxY + 28, info.frame.minY - 26) }
        metadata.frame = CGRect(x: 0, y: authorY + h + 50, width: detailsWidth, height: 18)
        metadata.isHidden = extra == 0
        rail.frame.origin.y = max(tabs.frame.maxY + 6, info.frame.minY + authorY - rail.frame.height - 12)
        avatar.frame = CGRect(x: 0, y: authorY, width: 36, height: 36)
        let nameWidth = max(0, min(ceil(nameLabel.intrinsicContentSize.width), titleWidth - (verifiedIcon.isHidden ? 0 : 20)))
        nameLabel.frame = CGRect(x: 44, y: authorY, width: nameWidth, height: 19)
        verifiedIcon.frame = CGRect(x: 48 + nameWidth, y: authorY + 1, width: 16, height: 16)
        audience.frame = CGRect(x: 44, y: authorY + 19, width: titleWidth, height: 16)
        captionScroll.frame = CGRect(x: 0, y: authorY + 46, width: detailsWidth, height: h)
        caption.frame = CGRect(x: 0, y: 0, width: detailsWidth, height: actual)
        captionScroll.contentSize = caption.bounds.size
        captionScroll.isScrollEnabled = expanded && actual > h
        if !expanded { captionScroll.contentOffset = .zero }
    }

    @objc private func toggleCaption() {
        expanded.toggle()
        noteExpanded = false
        layoutInfo()
    }

    private func layoutRefreshIndicator() {
        guard refreshPill.superview != nil else { return }
        let maxWidth = max(80, view.bounds.width - 24)
        let labelWidth = ceil(refreshLabel.sizeThatFits(CGSize(width: maxWidth - 54, height: 30)).width)
        let width = min(maxWidth, labelWidth + 54)
        refreshPill.frame = CGRect(x: (view.bounds.width - width) / 2, y: tabs.frame.maxY + 8, width: width, height: 36)
        let iconFrame = CGRect(x: 13, y: 9, width: 18, height: 18)
        refreshIcon.frame = iconFrame
        refreshSpinner.frame = iconFrame
        refreshLabel.frame = CGRect(x: 39, y: 0, width: width - 50, height: 36)
    }

    private func updateRefreshIndicator() {
        if refreshing {
            refreshPill.isHidden = false
            refreshPill.alpha = 1
            refreshIcon.isHidden = true
            refreshSpinner.isHidden = false
            refreshSpinner.startAnimating()
            refreshLabel.text = tr("Обновление…", "Refreshing…")
            layoutRefreshIndicator()
            return
        }
        refreshSpinner.stopAnimating()
        refreshSpinner.isHidden = true
        if pullRaw <= 2 {
            refreshPill.isHidden = true
            return
        }
        let armed = pullRaw >= 64
        refreshIcon.isHidden = false
        refreshIcon.transform = armed ? CGAffineTransform(rotationAngle: .pi) : .identity
        refreshLabel.text = armed ? tr("Отпустите, чтобы обновить", "Release to refresh") : tr("Потяните, чтобы обновить", "Pull to refresh")
        refreshPill.isHidden = false
        refreshPill.alpha = min(1, max(0.25, pullRaw / 64))
        layoutRefreshIndicator()
    }

    private func updateChrome(progress: CGFloat) {
        guard !mini else { return }
        let alpha = max(0, min(1, 1 - progress * 1.8))
        seekPanel.alpha = alpha
        info.alpha = alpha
        rail.alpha = alpha
        reviewBar.alpha = alpha
    }

    private func prepareNeighbors() {
        for slot in 0..<3 {
            guard preferences.preload else {
                players[slot].prepare([], session: feed.details)
                continue
            }
            let activeIndex = index + slot - 1
            let targets = [activeIndex + 3, activeIndex - 3].compactMap { j -> PawlyGramClip? in
                return feed.items.indices.contains(j) ? feed.items[j] : nil
            }
            players[slot].prepare(targets, session: feed.details)
        }
    }

    private func updateSlots() {
        for slot in 0..<3 {
            let itemIndex = index + slot - 1
            if (preferences.preload || slot == 1 || abs(pagingOffset) > 0) && feed.items.indices.contains(itemIndex) {
                let clip = feed.items[itemIndex]
                if slotClips[slot] != clip.id || !players[slot].holds(clip) {
                    slotClips[slot] = clip.id
                    players[slot].show(clip, session: feed.details)
                }
            } else if slot != 1 && slotClips[slot] != nil {
                slotClips[slot] = nil
                players[slot].clear(loading: false, reuse: true)
            }
        }
        stageLoading = false
        prepareNeighbors()
    }

    private func clearStage(loading: Bool) {
        endZoom(animated: false)
        pagingAnimationID += 1
        pagingAnimator?.stopAnimation(true)
        pagingAnimator = nil
        pagingOffset = 0
        players[0].setCurrent(false)
        players[1].setCurrent(false)
        players[2].setCurrent(false)
        audioPlayer?.audible = false
        audioPlayer = nil
        setAudio(false)
        for i in 0..<3 {
            players[i].clear(loading: i == 1 && loading, reuse: false)
        }
        players[1].setCurrent(true)
        slotClips = [nil, nil, nil]
        stageLoading = loading
        if !mini {
            seekPanel.alpha = 1
            info.alpha = 1
            rail.alpha = 1
            reviewBar.alpha = 1
        }
        layoutSlots()
    }

    private func resetStage(keepPosition: Bool = false) {
        viewing = PGViewing()
        cancelTaps()
        lastRendered = nil
        lastPostId = nil
        if !keepPosition { lastFriendKey = nil }
        expanded = false
        captionScroll.contentOffset = .zero
        avatarTask?.cancel()
        stopBoost()
        pendingStep = 0
        edgeLoader.stopAnimating()
        clearStage(loading: false)
    }

    private func retryCurrentClip() {
        guard let clip = current else { return }
        if clip.photos.isEmpty { currentPlayer.waitingForRecovery() }
        else { slotClips[1] = nil }
        if !feed.retry(clip) { currentPlayer.recoveryFailed() }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        statusBar.statusBarStyle = .White
        if let tabs = parent as? TabBarControllerImpl, tabs.currentController === self {
            tabs.statusBar.statusBarStyle = .White
        }
        showing = true
        hasOpened = true
        guard feed.hasAccess else { checkClipAccess(explicit: false); return }
        activateFeed()
    }

    private func checkClipAccess(explicit: Bool) {
        guard !feed.checkingAccess else { return }
        feed.checkAccess { [weak self] allowed in
            guard let self, self.showing else { return }
            if allowed {
                self.statusPanel.isHidden = true
                self.activateFeed()
            } else {
                self.render()
                if explicit {
                    let alert = UIAlertController(title: self.tr("Подтверждение не получено", "No confirmation yet"),
                        message: self.tr("Откройте правила в @pawlygrambot с этого аккаунта, примите их и вернитесь сюда. Если вы уже согласились, откройте /rules ещё раз и проверьте соединение.", "Open /rules in @pawlygrambot with this account, accept and return. If you already did, reopen /rules and check your connection."), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: self.tr("Понятно", "OK"), style: .default))
                    self.present(alert, animated: true)
                }
            }
        }
        if !feed.hasAccess { render() }
    }

    private func activateFeed() {
        reviewBar.editor.detect(context) { [weak self] in
            guard let self else { return }
            self.buttons.last?.menu = self.menu()
        }
        if returningFromMessage {
            returningFromMessage = false
            if players.count == 3 && pendingOpen == nil { currentPlayer.restoreAfterVoice() }
        }
        if mini { restore() }
        let previous = preferences
        preferences = PawlyGramClipsSettings(context: context)
        applyMaterials()
        feed.videoCache.configure(megabytes: preferences.videoCacheMB)
        if previous.showShareNotes != preferences.showShareNotes { clearSender() }
        if previous.startMuted != preferences.startMuted { muted = preferences.startMuted }
        for player in players { player.imageBudget = preferences.smallCache ? 5 : 16 }
        layoutVideo()
        feed.checkControl()
        feed.preferHighQuality(preferences.preferHD)
        rebuildTabs()
        beginTracking()
        let leaveLiked = (feed.likedOnly && !preferences.showLikes) || (feed.friends && !feed.reviewing && !preferences.showFriends)
        let refreshFriends = feed.friends && !feed.reviewing && (feed.friendSourcesChanged(preferences) || resetFriends)
        let changeOrder = feed.scope == nil && !feed.likedOnly && !feed.friends && (preferences.shuffle != feed.shuffle || preferences.recommendations != feed.personalize || feed.recommendations.reloadNeeded)
        if leaveLiked || changeOrder {
            index = 0
            tabs.selectedSegmentIndex = 0
            clearSender()
        }
        layoutActions()
        feed.configure(shuffle: preferences.shuffle, personalize: preferences.recommendations, preload: preferences.preload, index: index)
        if let scope = requestedScope {
            requestedScope = nil
            presentSelection(scope)
            return
        }
        if let pending = pendingOpen {
            pendingOpen = nil
            openPost(pending.url, message: pending.message, key: pending.key)
            return
        }
        if leaveLiked || changeOrder || refreshFriends {
            changeTab()
            return
        }
        feed.open(at: index)
        render()
        currentPlayer.resumeIfExpected()
        if let current { feed.refreshPost(current) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        storyOpening.set(nil)
        if !PawlyGramClipsSettings(context: context).clipsTab {
            DispatchQueue.main.async { [weak self] in self?.updateTabs?() }
        }
        endZoom(animated: false)
        stopBoost()
        if !mini { markDisplayedFriend() }
        soundTask?.cancel()
        soundTask = nil
        showing = false
        cancelTaps()
        if returningFromMessage && !mini && players.count == 3 {
            watchTimer?.invalidate()
            watchTimer = nil
            currentPlayer.suspendForVoice()
        } else if !mini { suspend() }
    }

    private func suspend() {
        watchTimer?.invalidate()
        watchTimer = nil
        resetStage(keepPosition: true)
        pullRaw = 0
        refreshing = false
        updateRefreshIndicator()
    }

    @objc private func memoryWarning() {
        releaseCache(keepingOpenChats: true)
    }

    private func releaseCache(keepingOpenChats: Bool = false) {
        coverTask?.cancel()
        feed.clearCache(keepingOpenChats: keepingOpenChats)
        for player in players { player.trim() }
    }

    @objc private func background() {
        feed.stopWarmup()
        if mini { restore() }
        suspend()
    }

    @objc private func foreground() {
        if !hasOpened && !showing && preferences.clipsTab { feed.checkControl() }
        if showing {
            guard feed.hasAccess else { checkClipAccess(explicit: false); return }
            feed.checkControl(force: true)
            beginTracking()
            feed.open(at: index)
            render()
        }
    }

    private func received() {
        guard UIApplication.shared.applicationState != .background else { return }
        if let grid = selectionGrid {
            grid.refreshGrid()
            return
        }
        guard showing || mini else { return }
        if refreshing && (!feed.loading || !feed.items.isEmpty) {
            refreshing = false
            pullRaw = 0
            updateRefreshIndicator()
        }
        if feed.items.isEmpty {
            index = 0
            pendingStep = 0
            edgeLoader.stopAnimating()
            render()
            return
        }
        index = feed.anchorIndex(previous: lastFriendKey) ?? min(index, feed.items.count - 1)
        if pendingStep != 0 {
            let step = pendingStep
            if feed.items.indices.contains(index + step) {
                cancelPendingStep()
                updateSlots()
                _ = interruptPagingAnimation()
                settle(step: step)
                return
            } else if feed.anchored ? feed.chatEdge(step) != .loading : !feed.loading {
                cancelPendingStep()
                if feed.anchored { chatEdgeNotice(step) } else { endNotice() }
            }
        }
        if current?.friendKey != lastFriendKey || current?.id != lastRendered || current?.channelId != lastPostId || info.isHidden {
            render()
        } else {
            updateSlots()
            updateButtons()
        }
    }

    private func cancelPendingStep() {
        pendingStep = 0
        edgeLoader.stopAnimating()
    }

    private func chatEdgeNotice(_ step: Int) {
        guard !mini else { return }
        switch feed.chatEdge(step) {
        case .loading:
            break
        case .retry:
            notice(tr("Не удалось проверить чат. Смахните ещё раз", "Couldn’t load the chat. Swipe again to retry"))
        case .more:
            notice(tr("Смахните ещё раз, чтобы продолжить поиск", "Swipe again to keep looking"))
        case .unavailable:
            notice(tr("Оставшиеся клипы недоступны", "The remaining clips are unavailable"))
        case .end:
            if feed.reviewing {
                notice(step < 0 ? tr("Это первая карточка в чате", "First review card in this chat") : tr("Это последняя карточка в чате", "Last review card in this chat"))
            } else {
                notice(step < 0 ? tr("Это первый клип в чате", "First clip in this chat") : tr("Это последний клип в чате. Нажмите «Друзья», чтобы открыть общую ленту", "Last clip in this chat. Tap Friends for all chats"), symbol: "checkmark.circle")
            }
        }
    }

    private func endNotice() {
        if mini { return }
        if !feed.submissions.isEmpty {
            if feed.failed && !feed.finishedCatalog {
                feed.extendSelection()
                notice(tr("Загружаем оставшиеся заявки", "Loading more submissions"))
                return
            }
            notice(tr("Конец подборки заявок", "End of submissions"), symbol: "checkmark.circle")
            return
        }
        if let scope = feed.scope, feed.finishedCatalog && !feed.failed {
            switch scope.match {
            case .topic: notice(tr("Вы досмотрели тему «\(scope.title)»", "End of topic “\(scope.title)”"), symbol: "checkmark.circle")
            case .sound: notice(tr("Это все клипы с этим звуком", "That's all for this sound"), symbol: "music.note")
            }
            return
        }
        if feed.canReplay {
            guard presentedViewController == nil else { return }
            let alert = UIAlertController(title: tr("Новых клипов пока нет", "You're all caught up"),
                message: tr("Можно снова посмотреть клипы из рекомендаций. Ваши интересы сохранятся.", "Watch your recommendations again without changing your interests."),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: tr("Сбросить просмотренные", "Reset watched clips"), style: .default) { [weak self] _ in
                self?.replayWatched()
            })
            alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
            present(alert, animated: true)
            return
        }
        if feed.reviewing {
            notice(tr("Это последняя карточка в чате", "Last review card in this chat"))
            return
        }
        if feed.friends && !feed.failed && !feed.hasOlder {
            notice(tr("Вы посмотрели все клипы друзей", "All friends’ clips watched"), symbol: "checkmark.circle")
            return
        }
        notice(feed.failed ? tr("Часть публикаций недоступна. Обновите ленту", "Some posts are unavailable. Refresh to retry") : tr("Это все публикации", "You're all caught up"))
    }

    private func updateReview() {
        let card = current.flatMap { clip in
            feed.submission(clip) ?? feed.sender(clip).flatMap { PGReviewCard($0) }
        }
        reviewBar.update(card, russian: russian, hidden: clean || mini || !feed.reviewing || card?.link.lastPathComponent != current?.id)
    }

    private func render() {
        guard feed.hasAccess else {
            for item: UIView in [tabs, tabGlass, rail, info, empty, seenRow, seekPanel, reviewBar] { item.isHidden = true }
            edgeLoader.stopAnimating()
            statusPanel.display(image: PawlyGramSupportBadge.heroPoster,
                title: tr("Перед первым клипом", "Before your first clip"),
                subtitle: tr("Правила нужны только для функций TikTok. Telegram работает и без них.", "Only TikTok features need this step. Telegram works without them."),
                rows: [
                    ("film.fill", tr("Открытые репосты и заявки попадают в ленту автоматически. Возможен спорный или неприятный контент. Для жалобы нажмите •••.", "Public reposts and submissions can appear automatically. Some clips may be upsetting. Tap ••• to report.")),
                    ("bubble.left.and.bubble.right.fill", tr("Комментарии видны всем. Без ссылок, спама и травли.", "Comments are public. No links, spam or harassment.")),
                    ("play.rectangle.fill", tr("Клипы и обложки могут загружаться с TikTok. Сервис увидит ваш IP.", "TikTok may receive your IP when loading clips or covers.")),
                    ("checkmark.shield.fill", tr("Бот сохранит ваш Telegram ID, дату и версию правил. После согласия вернитесь сюда.", "The bot records your Telegram ID, time and rules version. Come back after accepting."))
                ], button: tr("Открыть правила в боте", "Review rules in the bot"),
                alternative: feed.checkingAccess ? tr("Проверяем…", "Checking…") : tr("Проверить доступ", "Check access"),
                openLink: pendingOpen == nil ? tr("Мои комментарии", "My comments") : tr("Открыть ссылку вне PawlyGram", "Open link outside PawlyGram"))
            return
        }
        statusPanel.isHidden = true
        if let grid = selectionGrid { grid.refreshGrid(); return }
        let clip = current
        scopeButton.isHidden = clean || feed.scope == nil || !feed.permitted
        if let scope = feed.scope { scopeButton.setTitle("   " + scope.title + "   ×   ", for: .normal) }
        updateReview()
        tabs.isHidden = clean || tabs.numberOfSegments < 2 || feed.disabledReason != nil || feed.recommendations.monitor.needsUpdate
        tabGlass.isHidden = tabs.isHidden
        empty.isHidden = clip != nil || feed.loading
        seenRow.isHidden = empty.isHidden || !feed.permitted || !feed.friends || feed.reviewing || !feed.hasFriendSources
        if !seenRow.isHidden {
            seenLabel.text = tr("Показывать просмотренные", "Include watched clips")
            seenToggle.accessibilityLabel = seenLabel.text
            seenToggle.isOn = preferences.includeSeen
        }
        info.isHidden = clean || clip == nil
        rail.isHidden = clean || clip == nil
        guard let clip else {
            seekPanel.isHidden = true
            clearStage(loading: feed.loading)
            guard !feed.loading else { return }
            let message: String
            if feed.recommendations.monitor.needsUpdate {
                message = tr("Обновите PawlyGram", "Update PawlyGram")
                seenRow.isHidden = true
            } else if let reason = feed.disabledReason {
                message = reason.trimmingCharacters(in: .whitespacesAndNewlines)
                seenRow.isHidden = true
            } else if !feed.permitted {
                message = tr("Не удалось проверить доступность ленты", "Could not check feed availability")
                seenRow.isHidden = true
            } else if feed.anchored {
                message = tr("Не удалось открыть клип из чата", "Could not open this clip")
                seenRow.isHidden = true
            } else if feed.friends && !feed.hasFriendSources {
                message = tr("Выберите чаты в настройках клипов", "Choose chats in Clips Settings")
            } else if feed.hasOlder {
                message = tr("Продолжить поиск клипов", "Keep looking for clips")
            } else if feed.canReplay {
                message = tr("Новых клипов пока нет", "You're all caught up")
            } else if feed.failed {
                message = tr("Не удалось загрузить публикации", "Could not load posts")
            } else if feed.scope != nil {
                message = tr("Здесь пока нет доступных клипов", "No clips available here yet")
            } else if feed.finishedCatalog {
                message = tr("Все клипы просмотрены", "You're all caught up")
            } else if feed.friends && feed.hasWatchedMatches {
                message = tr("Вы посмотрели все клипы друзей", "All friends’ clips watched")
            } else if feed.friends {
                message = tr("За этот период клипов нет", "No clips in this period")
            } else {
                message = feed.likedOnly ? tr("Пока нет лайков", "No liked posts yet") : tr("Пока нет публикаций", "No posts yet")
            }
            let repeatSeen = feed.canReplay
            let hint = repeatSeen ? tr("\nСбросить просмотренные", "\nReset watched clips") : tr("\nНажмите для обновления", "\nTap to refresh")
            if feed.recommendations.monitor.needsUpdate, let header = feed.recommendations.monitor.lastHeader {
                let currentBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                let installed = tr("Установлена", "Installed") + " · \(currentVersion) (\(currentBuild))"
                let latest = tr("Доступна", "Available") + " · \(header.version) (\(header.build))"
                showFeedStatus(symbol: "arrow.down.circle.fill", title: message, detail: installed + "\n" + latest,
                               action: tr("Обновить PawlyGram", "Update PawlyGram"))
            } else if feed.disabledReason != nil {
                let reason = message.isEmpty ? tr("Попробуйте зайти немного позже.", "Please check back later.") : message
                showFeedStatus(symbol: "pause.circle.fill", title: tr("Лента на паузе", "Feed paused"),
                               detail: reason, action: tr("Проверить снова", "Check again"))
            } else {
                empty.backgroundColor = .clear
                empty.accessibilityLabel = nil
                empty.setAttributedTitle(nil, for: .normal)
                empty.setTitle(message + (feed.hasOlder ? "" : hint), for: .normal)
            }
            return
        }
        stageLoading = false
        feed.locateVisiblePost(clip)
        lastPostId = clip.channelId
        let changedShare = lastFriendKey != clip.friendKey
        lastFriendKey = clip.friendKey
        setSender(feed.reviewing ? nil : sourceMessage(for: clip))
        if lastRendered != clip.id || changedShare {
            endZoom(animated: false)
            cancelTaps()
            stopBoost()
            expanded = false
            lastRendered = clip.id
            let type = clip.photos.isEmpty ? "видео" : "фото"
            feed.recommendations.monitor.log.add("Просмотр · \(type) · \(index + 1)/\(feed.items.count) · пост \(clip.channelId != nil) · звук \(clip.musicId != nil) · вписать в экран \(preferences.fitVideo)")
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
        updateSlots()
        prepareSoundIcon(clip)
        suggestionVisible = feed.noDiscussion(clip)
        buttons.last?.menu = menu()
        nameLabel.text = clip.author
        verifiedIcon.isHidden = !clip.verified
        verifiedIcon.image = clip.verified ? Self.blueCheck : nil
        nameLabel.accessibilityLabel = clip.author + (clip.verified ? tr(", подтверждён в TikTok", ", verified on TikTok") : "")
        audience.text = clip.followers.map { compact($0) + tr(" подп.", " followers") } ?? "@\(clip.handle)"
        let description = NSMutableAttributedString(string: clip.caption, attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.white])
        for range in PawlyGramClip.hashtags(in: clip.caption) {
            description.addAttributes([.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: UIColor(white: 0.86, alpha: 1)], range: range)
        }
        caption.attributedText = description
        var parts: [String] = []
        if let views = clip.views { parts.append(compact(views) + tr(" просм.", " views")) }
        if let date = clip.posted {
            let locale = Locale(identifier: tr("ru_RU", "en_US"))
            let age = -date.timeIntervalSinceNow
            if age >= 0 && age < 7 * 86400 {
                let relative = RelativeDateTimeFormatter()
                relative.locale = locale
                relative.dateTimeStyle = .numeric
                parts.append(age < 60 ? tr("только что", "just now") : relative.localizedString(for: date, relativeTo: Date()))
            } else {
                let fmt = DateFormatter()
                fmt.locale = locale
                fmt.dateFormat = russian ? "d MMM yyyy 'в' HH:mm" : "MMM d, yyyy HH:mm"
                parts.append(fmt.string(from: date))
            }
        }
        metadata.text = parts.joined(separator: "  ·  ")
        updateSenderPresentation()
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

    @objc private func pinchMedia(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            cancelTaps()
            guard showing, !mini, activeComments == nil, !refreshing, pendingStep == 0,
                  pagingAnimator == nil, pagingOffset == 0, currentPlayer.hasFrame,
                  gesture.numberOfTouches == 2, !scrubber.isTracking else { return }
            stopBoost()
            zoomOrigin = (gesture.location(in: stage), clean)
            toast?.removeFromSuperview()
            setClean(true)
            setZoomBarHidden?(true)
        case .changed:
            break
        default:
            endZoom(animated: true)
            return
        }
        guard let origin = zoomOrigin else { return }
        guard gesture.numberOfTouches == 2, gesture.scale.isFinite else {
            endZoom(animated: true)
            return
        }
        currentPlayer.zoom(from: origin.anchor, to: gesture.location(in: stage), scale: gesture.scale)
    }

    private func endZoom(animated: Bool) {
        guard let origin = zoomOrigin else { return }
        zoomOrigin = nil
        currentPlayer.resetZoom(animated: animated)
        setZoomBarHidden?(false)
        setClean(origin.clean)
    }

    @objc private func singleTap(_ gesture: UITapGestureRecognizer) {
        guard zoomOrigin == nil else { return }
        let now = CACurrentMediaTime()
        guard mini || (!clean && preferences.doubleTap && preferences.showLikes && current != nil) else {
            cancelTaps()
            tap()
            return
        }
        // Only the first tap waits. Every subsequent touch in a burst
        // animates immediately, without scheduling another pause.
        if delayedTap != nil || (!mini && now - lastBurst < 0.48) {
            delayedTap?.cancel()
            delayedTap = nil
            doubleTapped(gesture)
            return
        }
        let clipId = current?.id
        let inMini = mini
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.delayedTap = nil
            guard self.current?.id == clipId, self.mini == inMini, self.showing || self.mini,
                  self.pagingAnimator == nil, self.pagingOffset == 0, self.activeComments == nil, self.presentedViewController == nil else { return }
            self.tap()
        }
        delayedTap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelTaps() {
        delayedTap?.cancel()
        delayedTap = nil
        lastBurst = -10
    }

    @objc private func tap() {
        if mini {
            expandMini()
            return
        }
        if pagingAnimator != nil { return }
        if noteExpanded {
            toggleSharedNote()
            return
        }
        if expanded {
            toggleCaption()
            return
        }
        if clean { setClean(false); return }
        players[1].toggle()
        syncTime(nil)
        UIView.animate(withDuration: 0.22, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.layoutInfo()
        }
    }

    override func tabBarSwipeAllowedDirections(at point: CGPoint) -> InteractiveTransitionGestureRecognizerDirections {
        if !mini && players.count == 3 && (zoomOrigin != nil || currentPlayer.hasSlides || !seekPanel.isHidden) { return [] }
        return super.tabBarSwipeAllowedDirections(at: point)
    }

    private func pagingDisplayOffset(raw: CGFloat) -> CGFloat {
        let height = stage.bounds.height
        guard height > 0 else { return 0 }
        if raw < 0 {
            if index + 1 < feed.items.count {
                if raw >= -height { return raw }
                return -height + (raw + height) * 0.18
            }
            return -min(height * 0.22, -raw * 0.30)
        } else if raw > 0 {
            if index > 0 {
                if raw <= height { return raw }
                return height + (raw - height) * 0.18
            }
            return min(height * 0.22, raw * 0.30)
        }
        return 0
    }

    private func determinePanMode(_ translation: CGPoint) {
        guard panMode == .undecided else { return }
        guard abs(translation.x) >= 3 || abs(translation.y) >= 3 else { return }
        let horizontal = abs(translation.x) > abs(translation.y)
        if mini && panStartLocation.y < 34 {
            panMode = .move
        } else if horizontal {
            if currentPlayer.hasSlides {
                panMode = .photo
                currentPlayer.beginPhotoDrag()
            } else if mini {
                panMode = .move
            } else {
                panMode = .ignored
            }
        } else {
            panMode = .page
            if pagingAnimator != nil {
                _ = interruptPagingAnimation()
            }
            panBaseOffset = pagingOffset
            panRaw = panBaseOffset
        }
    }

    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        guard zoomOrigin == nil else { return }
        let reference = stage.superview ?? stage
        let translation = gesture.translation(in: reference)
        let velocity = gesture.velocity(in: reference)
        switch gesture.state {
        case .began:
            cancelTaps()
            cancelPendingStep()
            panMode = .undecided
            panStartLocation = gesture.location(in: stage)
            panBaseOffset = 0
            panRaw = 0
            if mini { miniOrigin = stage.frame.origin }
        case .changed, .ended, .cancelled:
            determinePanMode(translation)
            guard panMode != .undecided else { return }
            switch panMode {
            case .photo:
                if gesture.state == .changed {
                    currentPlayer.setPhotoOffset(translation.x)
                } else {
                    let dx = translation.x + velocity.x * 0.10
                    let threshold = max(28, min(72, stage.bounds.width * 0.18))
                    var step = 0
                    if gesture.state == .ended {
                        if dx < -threshold || velocity.x < -500 {
                            step = 1
                        } else if dx > threshold || velocity.x > 500 {
                            step = -1
                        }
                    }
                    currentPlayer.completePhotoSwipe(step: step, session: feed.details)
                }
            case .ignored:
                break
            case .move:
                guard mini, let window = stage.window else { return }
                let safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 8, dy: 8)
                if gesture.state == .changed {
                    let x = miniOrigin.x + translation.x
                    let maxY = max(safe.minY, safe.maxY - stage.bounds.height)
                    let y = min(max(safe.minY, miniOrigin.y + translation.y), maxY)
                    stage.frame.origin = CGPoint(x: x, y: y)
                } else if gesture.state == .ended {
                    let x = stage.frame.midX
                    let width = stage.bounds.width
                    if x < -width * 0.08 || x > window.bounds.width + width * 0.08 {
                        isClosingMini = true
                        stage.isUserInteractionEnabled = false
                        let edge = x < 0 ? -width : window.bounds.width
                        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                            self.stage.frame.origin.x = edge
                        } completion: { [weak self] _ in
                            guard let self, self.isClosingMini else { return }
                            self.closeMini()
                        }
                        return
                    }
                    dockMini(safe)
                } else {
                    dockMini(safe)
                }
            case .page:
                panRaw = panBaseOffset + translation.y
                pagingOffset = pagingDisplayOffset(raw: panRaw)
                if !preferences.preload && pagingOffset != 0 {
                    let slot = pagingOffset < 0 ? 2 : 0
                    if slotClips[slot] == nil && feed.items.indices.contains(index + slot - 1) { updateSlots() }
                }
                layoutSlots()
                let h = max(stage.bounds.height, 1)
                updateChrome(progress: min(1, abs(pagingOffset) / h))
                if index == 0 && !mini && !feed.friends && panRaw > 0 {
                    pullRaw = panRaw
                } else {
                    pullRaw = 0
                }
                updateRefreshIndicator()
                if gesture.state == .ended || gesture.state == .cancelled {
                    finishPagePan(cancelled: gesture.state == .cancelled, velocity: velocity)
                }
            case .undecided:
                break
            }
        default:
            break
        }
    }

    private func finishPagePan(cancelled: Bool, velocity: CGPoint) {
        let h = max(stage.bounds.height, 1)
        if !cancelled && index == 0 && feed.friends && panRaw > 0 {
            if (panRaw >= 64 && velocity.y > -250) || velocity.y >= 600 {
                if feed.anchored {
                    handleEdgeSwipe(-1)
                } else {
                    settle(step: 0)
                    if !mini { notice(tr("Это начало ленты. Для обновления нажмите «Друзья»", "Start of the feed. Tap Friends to refresh")) }
                }
            } else {
                settle(step: 0)
            }
            return
        }
        if !cancelled && index == 0 && !mini && !feed.friends && panRaw > 0 {
            let shouldRefresh = panRaw >= 64 && velocity.y > -250
            pullRaw = 0
            if shouldRefresh {
                refresh()
                return
            }
            updateRefreshIndicator()
            settle(step: 0)
            return
        }
        pullRaw = 0
        updateRefreshIndicator()
        var step = 0
        if !cancelled {
            let threshold = max(40, h * 0.22)
            let flick: CGFloat = mini ? 450 : 600
            let projected = pagingOffset + velocity.y * 0.18
            if panRaw < 0 {
                if index + 1 < feed.items.count {
                    if projected < -threshold || velocity.y < -flick || pagingOffset <= -h * 0.5 {
                        step = 1
                    }
                } else {
                    let rawProjected = panRaw + velocity.y * 0.18
                    if rawProjected < -threshold || velocity.y < -flick {
                        step = 1
                    }
                }
            } else if panRaw > 0 {
                if index > 0 {
                    if projected > threshold || velocity.y > flick || pagingOffset >= h * 0.5 {
                        step = -1
                    }
                }
            }
        }
        if step == 1 && index + 1 >= feed.items.count {
            handleEdgeSwipe(1)
            return
        }
        if step == -1 && index == 0 { step = 0 }
        settle(step: step)
    }

    private func handleEdgeSwipe(_ step: Int) {
        markDisplayedFriend()
        if feed.anchored { feed.seekChat(step, at: index) }
        else { feed.open(at: index) }
        if feed.items.indices.contains(index + step) {
            updateSlots()
            settle(step: step)
            return
        }
        if feed.anchored ? feed.chatEdge(step) == .loading : feed.loading {
            pendingStep = step
            edgeLoader.center = edgeLoaderCenter()
            edgeLoader.startAnimating()
        } else if feed.anchored {
            chatEdgeNotice(step)
        } else {
            endNotice()
        }
        settle(step: 0)
    }

    private func interruptPagingAnimation() -> CGFloat? {
        guard let animator = pagingAnimator else { return nil }
        let h = max(stage.bounds.height, 1)
        let presentationY = players[1].layer.presentation()?.frame.minY
        pagingAnimationID += 1
        animator.stopAnimation(false)
        animator.finishAnimation(at: .current)
        pagingAnimator = nil
        pagingOffset = max(-h, min(h, presentationY ?? pagingOffset))
        layoutSlots()
        updateChrome(progress: min(1, abs(pagingOffset) / h))
        return pagingOffset
    }

    private func settle(step: Int) {
        guard current != nil else { return }
        let h = stage.bounds.height
        if h <= 1 {
            if step == 0 {
                pagingOffset = 0
                layoutSlots()
            } else {
                finishStep(step)
            }
            return
        }
        if step != 0 {
            let target = index + step
            guard target >= 0, target < feed.items.count else {
                settle(step: 0)
                return
            }
        }
        if UIAccessibility.isReduceMotionEnabled || stage.window == nil {
            if step == 0 {
                pagingOffset = 0
                layoutSlots()
                if !mini {
                    seekPanel.alpha = 1
                    info.alpha = 1
                    rail.alpha = 1
                    reviewBar.alpha = 1
                }
            } else {
                finishStep(step)
            }
            return
        }
        if step != 0 && !preferences.preload {
            let target = index + step
            let slot = 1 + step
            if slotClips[slot] != feed.items[target].id {
                slotClips[slot] = feed.items[target].id
                players[slot].show(feed.items[target], session: feed.details)
            }
        }
        let targetOffset = -CGFloat(step) * h
        let distance = abs(targetOffset - pagingOffset)
        let fraction = min(1, distance / h)
        let duration = step == 0 ? 0.22 : 0.18 + 0.08 * fraction
        pagingAnimationID += 1
        let id = pagingAnimationID
        let animator = UIViewPropertyAnimator(duration: duration, curve: .easeOut) { [weak self] in
            guard let self else { return }
            self.pagingOffset = targetOffset
            self.layoutSlots()
            if !self.mini {
                let alpha: CGFloat = step == 0 ? 1 : 0
                self.seekPanel.alpha = alpha
                self.info.alpha = alpha
                self.rail.alpha = alpha
            }
        }
        pagingAnimator = animator
        animator.addCompletion { [weak self] position in
            guard let self, self.pagingAnimationID == id, position == .end else { return }
            self.pagingAnimator = nil
            if step == 0 {
                self.pagingOffset = 0
                self.layoutSlots()
                if !self.mini {
                    self.seekPanel.alpha = 1
                    self.info.alpha = 1
                    self.rail.alpha = 1
                }
            } else {
                self.finishStep(step)
            }
        }
        animator.startAnimation()
    }

    private func finishStep(_ step: Int, removeOutgoing: Bool = false) {
        endZoom(animated: false)
        cancelTaps()
        guard current != nil else { return }
        stopBoost()
        markDisplayedFriend()
        if step > 0, let clip = current, let id = feed.learningId(clip), currentPlayer.hasFrame, currentPlayer.advancing {
            viewing.sample(id: id, time: CACurrentMediaTime(), progress: currentPlayer.progress,
                           slide: currentPlayer.visibleSlide, count: clip.photos.count)
        }
        if step > 0, let clip = current, let id = feed.learningId(clip), viewing.id == id, viewing.seconds > 0 {
            let points = viewing.points
            let sample = viewing
            feed.recommendations.record(id) { value in
                value.saveSample(sample)
                if !value.seen || points > value.watched { value.watched = points }
                value.seen = true
            }
        }
        viewing = PGViewing()
        let oldCurrent = players[1]
        let target = step > 0 ? players[2] : players[0]
        oldCurrent.setCurrent(false)
        if step > 0 {
            let oldSlots = slotClips
            players = [players[1], players[2], players[0]]
            slotClips = [oldSlots[1], oldSlots[2], oldSlots[0]]
        } else {
            let oldSlots = slotClips
            players = [players[2], players[0], players[1]]
            slotClips = [oldSlots[2], oldSlots[0], oldSlots[1]]
        }
        if removeOutgoing {
            feed.removeDislikedPage(at: index)
        } else {
            index = min(max(0, index + step), max(0, feed.items.count - 1))
        }
        if step < 0, let clip = current, let id = feed.learningId(clip),
           feed.recommendations.history.events[id]?.seen == true {
            viewing.id = id
            viewing.manualReturn = true
        }
        if index != 0 && !feed.friends { clearSender() }
        lastWatched = nil
        seekPanel.alpha = 1
        pagingOffset = 0
        target.setCurrent(true)
        if !mini {
            seekPanel.alpha = 1
            info.alpha = 1
            rail.alpha = 1
            reviewBar.alpha = 1
        }
        layoutSlots()
        render()
        feed.open(at: index)
    }

    private func showFeedStatus(symbol: String, title: String, detail: String, action: String) {
        let update = feed.recommendations.monitor.needsUpdate
        empty.isHidden = true
        rail.isHidden = true
        tabs.isHidden = true
        tabGlass.isHidden = true
        statusPanel.display(image: UIImage(systemName: symbol), title: title,
            subtitle: update ? tr("Для просмотра клипов нужна новая версия приложения.", "Clips requires a newer app version.") :
                tr("Клипы временно недоступны. Чаты и звонки продолжают работать.", "Clips is temporarily unavailable. Chats and calls still work."),
            rows: [(update ? "square.and.arrow.down" : "info.circle", detail),
                   ("bubble.left.and.bubble.right", tr("Новости и ход работ — в @pawlygram.", "Find updates in @pawlygram."))],
            button: action, alternative: update ? tr("Проверить снова", "Check again") : nil)
    }

    @objc private func emptyTapped() {
        if feed.recommendations.monitor.needsUpdate, let url = URL(string: "https://github.com/larrymandes/PawlyGram-iOS/releases/latest") {
            UIApplication.shared.open(url)
            return
        }
        if feed.disabledReason != nil { feed.checkControl(force: true); return }
        if feed.anchored, let sharedPost {
            openPost(sharedPost.url, message: sharedPost.message, key: sourceKey)
            return
        }
        if feed.canReplay { replayWatched() }
        else if feed.hasOlder && feed.items.isEmpty { feed.morePages() }
        else { refresh() }
    }

    private func replayWatched() {
        guard feed.permitted, !feed.likedOnly, !feed.friends else { return }
        sharedPost = nil
        sourceKey = nil
        lastWatched = nil
        index = 0
        clearSender()
        resetStage()
        feed.recommendations.resetSeen()
        feed.reset(liked: false, reload: feed.shuffle)
        render()
    }

    @objc private func includeWatched() {
        var settings = PawlyGramClipsSettings(context: context)
        settings.includeSeen = seenToggle.isOn
        settings.save(context: context)
        preferences = settings
        refresh()
    }

    @objc private func repeatTab(_ gesture: UITapGestureRecognizer) {
        guard tabs.bounds.width > 0, !feed.likedOnly, CACurrentMediaTime() - lastSwitchTime > 0.15 else { return }
        let position = gesture.location(in: tabs).x / tabs.bounds.width
        let fraction = tabs.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 1 - position : position
        let segment = Int(fraction * CGFloat(tabs.numberOfSegments))
        guard segment == tabs.selectedSegmentIndex, segment == (feed.friends && feed.submissions.isEmpty ? 1 : 0) else { return }
        refresh()
    }

    @objc private func refresh() {
        guard !refreshing, feed.hasAccess else { return }
        if feed.isSelection { clearScope(); return }
        markDisplayedFriend()
        if let clip = current, let id = feed.learningId(clip) {
            feed.recommendations.noteDisplay(id)
            if currentPlayer.hasFrame {
                let sample = viewing
                feed.recommendations.record(id) { value in
                    if sample.id == id && sample.seconds > 0 {
                        value.saveSample(sample)
                        if !value.seen || sample.points > value.watched { value.watched = sample.points }
                    }
                    value.seen = true
                    value.replayable = nil
                }
            }
        }
        sharedPost = nil
        sourceKey = nil
        lastWatched = nil
        refreshing = true
        setSender(nil)
        index = 0
        resetStage()
        pullRaw = 0
        updateRefreshIndicator()
        feed.reset(liked: isLiked, reload: true, friends: isFriends)
        render()
    }

    @objc private func boostSpeed(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            cancelTaps()
            guard zoomOrigin == nil, preferences.holdToSpeed, !mini, current != nil,
                  pagingAnimator == nil, pagingOffset == 0, !scrubber.isTracking else { return }
            boosting = players[1].boost(true)
            speedTag.isHidden = !boosting
            if boosting && preferences.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } else if [.ended, .failed, .cancelled].contains(gesture.state) {
            stopBoost()
        }
    }

    private func stopBoost() {
        guard boosting else { return }
        boosting = false
        speedTag.isHidden = true
        _ = players[1].boost(false)
    }

    func openPost(_ url: URL, message: EngineMessage? = nil, key: String? = nil) {
        requestedScope = nil
        guard showing, feed.hasAccess else {
            pendingOpen = (url, message, key)
            if showing { render() }
            return
        }
        if mini { restore() }
        setClean(false)
        if let message, let cards = PGReviewCard.submissions(message, opened: url) {
            presentSelection(nil, submissions: cards)
            return
        }
        let review = message.flatMap { PGReviewCard($0) }?.link == url
        let inChat = review || (preferences.showFriends && preferences.chatSequence)
        tabs.selectedSegmentIndex = inChat && preferences.showFriends ? 1 : 0
        index = 0
        pendingStep = 0
        sharedPost = message.map { (url, $0) }
        if let message, message.id.peerId.namespace == Namespaces.Peer.CloudUser { sharedPeers.insert(message.id.peerId) }
        clearSender()
        sourceKey = key
        lastWatched = nil
        resetStage()
        refreshing = false
        pullRaw = 0
        updateRefreshIndicator()
        info.isHidden = true
        rail.isHidden = true
        empty.isHidden = true
        edgeLoader.stopAnimating()
        feed.reset(liked: false, link: url, origin: message, friends: inChat)
        render()
    }

    @objc private func changeTab() {
        lastSwitchTime = CACurrentMediaTime()
        if !resetFriends { markDisplayedFriend() }
        index = 0
        setSender(nil)
        resetStage()
        refreshing = false
        pullRaw = 0
        updateRefreshIndicator()
        resetFriends = false
        sharedPost = nil
        sourceKey = nil
        lastWatched = nil
        feed.reset(liked: isLiked, friends: isFriends)
        render()
    }

    private var hideCommentAction: Bool {
        guard preferences.showComments else { return true }
        return current.map { feed.noDiscussion($0) } ?? false
    }

    private func updateButtons() {
        guard let clip = current, buttons.count == 4 else { return }
        let liked = feed.liked(clip, source: sourceMessage(for: clip), reactToShares: preferences.reactToShares)
        likeButton?.tintColor = liked ? .systemPink : .white
        likeButton?.isSelected = liked
        likeIcon?.tintColor = liked ? .systemPink : .white
        if suggestionVisible != feed.noDiscussion(clip) {
            suggestionVisible = feed.noDiscussion(clip)
            buttons.last?.menu = menu()
        }
        if buttons[1].isHidden != hideCommentAction {
            layoutActions()
            layoutInfo()
        }
        buttons[1].isEnabled = clip.channelId != nil || feed.canLocate(clip)
        buttons[1].alpha = clip.channelId != nil ? 1 : (buttons[1].isEnabled ? 0.72 : 0.45)
        let localHint = tr("Только на этом устройстве", "Only on this device")
        if sourceMessage(for: clip) != nil {
            likeButton?.accessibilityHint = preferences.reactToShares
                ? tr("Изменить реакцию в чате и на найденном посте канала", "Update the reaction in chat and on the matching channel post")
                : localHint
        } else {
            likeButton?.accessibilityHint = clip.channelId == nil ? localHint : nil
        }
        let values = [clip.counts[0], feed.comments(clip), clip.counts[2]]
        for (i, value) in values.enumerated() {
            counters[i].text = value.map { compact($0) } ?? "–"
            buttons[i].accessibilityValue = preferences.showCounts ? counters[i].text : nil
        }
    }

    private func notice(_ text: String, symbol: String? = nil) {
        toast?.removeFromSuperview()
        let pill = UIView()
        pill.backgroundColor = UIColor(white: 0.125, alpha: 0.97)
        pill.layer.cornerRadius = 24
        pill.layer.cornerCurve = .continuous
        pill.isUserInteractionEnabled = false
        let image = symbol.flatMap { UIImage(systemName: $0) }
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.textAlignment = image == nil ? .center : .natural
        let width = min(420, max(120, view.bounds.width - 32))
        let leading: CGFloat = image == nil ? 16 : 50
        let textWidth = width - leading - 16
        let height = max(50, ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height) + 24)
        pill.frame = CGRect(x: (view.bounds.width - width) / 2, y: max(tabs.frame.maxY, infoBottom - height), width: width, height: height)
        if let image {
            let icon = UIImageView(image: image)
            icon.contentMode = .scaleAspectFit
            icon.tintColor = .white
            icon.frame = CGRect(x: 16, y: (height - 22) / 2, width: 22, height: 22)
            pill.addSubview(icon)
        }
        label.frame = CGRect(x: leading, y: 12, width: textWidth, height: height - 24)
        pill.addSubview(label)
        view.addSubview(pill)
        toast = pill
        pill.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled { pill.transform = CGAffineTransform(translationX: 0, y: 8) }
        UIView.animate(withDuration: 0.2) {
            pill.alpha = 1
            pill.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak pill] in
            guard let pill else { return }
            UIView.animate(withDuration: 0.2, animations: {
                pill.alpha = 0
            }, completion: { _ in pill.removeFromSuperview() })
        }
    }

    @objc private func likeClip() {
        guard preferences.showLikes, let clip = current else { return }
        let adding = !feed.liked(clip, source: sourceMessage(for: clip), reactToShares: preferences.reactToShares)
        feed.toggle(clip, source: sourceMessage(for: clip), reactToShares: preferences.reactToShares)
        guard current?.id == clip.id else { return }
        let bounce = CAKeyframeAnimation(keyPath: "transform.scale")
        bounce.values = adding ? [0.76, 1.46, 0.91, 1.1, 1.0] : [1.0, 0.73, 1.0]
        bounce.duration = adding ? 0.38 : 0.18
        likeIcon?.layer.add(bounce, forKey: "heartBounce")
        if adding && preferences.haptics { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    @objc private func comments() {
        guard feed.permitted, preferences.showComments, let clip = current, !mini, activeComments == nil,
              presentedViewController == nil, pagingAnimator == nil, pagingOffset == 0 else { return }
        cancelTaps()
        cancelPendingStep()
        guard let id = feed.messageId(clip) else {
            guard feed.canLocate(clip) else { return }
            notice(tr("Ищем обсуждение…", "Finding discussion…"), symbol: "text.bubble")
            feed.locateVisiblePost(clip) { [weak self] found in
                guard let self, self.showing, self.pagingAnimator == nil, self.pagingOffset == 0,
                      let visible = self.current, visible.id == clip.id, visible.friendKey == clip.friendKey else { return }
                if found, self.feed.messageId(visible) != nil { self.comments() }
                else { self.notice(self.tr("Не удалось найти публикацию с комментариями", "Couldn’t find a post with comments")) }
            }
            return
        }
        let count = current.flatMap { feed.comments($0) } ?? 0
        let comments = PawlyGramClipComments(context: context, hearts: feed.hearts, postId: id, count: count, russian: russian)
        if let learn = feed.learningId(clip) {
            comments.sentForRecommendations = { [weak self] in self?.feed.recommendations.record(learn) { $0.commented = true } }
        }
        activeComments = comments
        comments.standardKeyboardHeight = { [weak self] in self?.currentlyAppliedLayout?.standardInputHeight }
        comments.audioFocus = { [weak self] busy in
            guard let self, self.showing else { return }
            if busy {
                self.currentPlayer.suspendForVoice()
            } else {
                self.currentPlayer.restoreAfterVoice()
            }
            self.layoutInfo()
        }
        comments.knownShares = sharedPeers.union(feed.sharedPeers)
        comments.foundShare = { [weak self] id in self?.sharedPeers.insert(id) }
        comments.log = { [weak self] in self?.feed.recommendations.monitor.log.add($0) }
        comments.openProfile = openProfile
        comments.openModerationBot = { [weak self] in self?.openBotLink?("https://t.me/pawlygrambot") }
        comments.openStories = { [weak self] peer in
            guard let self, self.showing, !self.mini, self.view.window != nil else { return }
            // The default avatar progress hook does not start anything without an AvatarNode.
            StoryContainerScreen.openPeerStoriesCustom(context: self.context, peerId: peer,
                isHidden: false, singlePeer: true, parentController: self,
                transitionIn: { nil }, transitionOut: { _ in nil }, setFocusedItem: { _ in },
                setProgress: { [weak self] signal in self?.storyOpening.set(signal.start()) })
        }
        comments.telegramNavigation = { [weak self] in self?.navigationController as? NavigationController }
        comments.updatedCount = { [weak self] total in
            self?.feed.updateComments(id: id, count: total)
        }
        let navigation = UINavigationController(rootViewController: comments)
        navigation.overrideUserInterfaceStyle = .dark
        navigation.view.overrideUserInterfaceStyle = .dark
        let bar = navigation.navigationBar
        let appearance = UINavigationBarAppearance()
        if comments.glass {
            appearance.configureWithTransparentBackground()
            appearance.shadowColor = .clear
        } else {
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = PawlyGramClipComments.canvas
        }
        appearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.compactAppearance = appearance
        bar.compactScrollEdgeAppearance = appearance
        bar.overrideUserInterfaceStyle = .dark
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            if #available(iOS 16.0, *) {
                sheet.detents = [.custom { $0.maximumDetentValue * PawlyGramClipComments.compactFraction }, .large()]
                sheet.selectedDetentIdentifier = sheet.detents.first?.identifier
            } else {
                sheet.detents = [.medium(), .large()]
                sheet.selectedDetentIdentifier = .medium
            }
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        if comments.liftVideo && !mini {
            comments.sheetPosition = { [weak self, weak comments] top in
                guard let self, self.activeComments === comments, self.players.count == 3 else { return }
                let y = top.flatMap { value -> CGFloat? in
                    guard let window = self.stage.window, !self.mini else { return nil }
                    return self.stage.convert(CGPoint(x: 0, y: value), from: window).y
                }
                let layout = PGVideoLayout.aboveComments(in: self.stage.bounds, sheetTop: y,
                    safeTop: max(self.topExclusion, self.stage.safeAreaInsets.top))
                let opacity = layout.opacity
                self.currentPlayer.commentViewport = layout.frame
                self.tabs.alpha = opacity
                self.tabGlass.alpha = opacity
                self.scopeButton.alpha = opacity
                self.rail.alpha = opacity
                self.info.alpha = opacity
                self.seekPanel.alpha = opacity
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.shade.opacity = Float(opacity)
                CATransaction.commit()
            }
        }
        present(navigation, animated: true) { [weak self, weak comments] in
            guard let self, let comments, self.activeComments === comments, self.players.count == 3 else { return }
            let height = Int(self.currentPlayer.commentViewport?.height ?? 0)
            self.feed.recommendations.monitor.log.add("Комментарии · стекло \(comments.glass) · видео сверху \(comments.liftVideo) · высота \(height)")
        }
    }

    @objc private func shareClip() {
        guard let clip = current else { return }
        let learn = feed.learningId(clip)
        shareLink?(feed.shareURL(clip), { [weak self] recipients in
            self?.sharedPeers.formUnion(recipients.filter { $0.namespace == Namespaces.Peer.CloudUser })
            if let learn { self?.feed.recommendations.record(learn) { $0.shared = true } }
        })
    }

    private func mark(_ positive: Bool) {
        guard let clip = current else { return }
        guard let learn = feed.learningId(clip), feed.recommendations.row(learn) != nil else { return }
        feed.recommendations.record(learn) { $0.mark = positive ? 1 : -1 }
        feed.recommendations.reloadNeeded = true
        if !positive, feed.isRecommendationFeed, sourceMessage(for: clip) == nil {
            cancelPendingStep()
            _ = interruptPagingAnimation()
            if feed.items.indices.contains(index + 1) {
                finishStep(1, removeOutgoing: true)
            } else {
                // There may be another page in the index. Never clamp back to a
                // previous item or leave the dismissed video playing at the end.
                refresh()
            }
        }
        notice(positive ? tr("Отмечено как интересное", "Marked as interesting") : tr("Отмечено как неинтересное", "Marked as not interested"),
               symbol: positive ? "hand.thumbsup" : "hand.thumbsdown")
    }

    private func rebuildTabs() {
        let selection = feed.friends && !feed.reviewing && preferences.showFriends ? 1 : (feed.likedOnly && preferences.showLikes ? (preferences.showFriends ? 2 : 1) : 0)
        tabs.removeAllSegments()
        var names = [tr("Для вас", "For You")]
        if preferences.showFriends { names.append(tr("Друзья", "Friends")) }
        if preferences.showLikes { names.append(tr("Нравится", "Liked")) }
        for (i, title) in names.enumerated() { tabs.insertSegment(withTitle: title, at: i, animated: false) }
        tabs.selectedSegmentIndex = selection
        let width: CGFloat = min(max(0, tabs.superview?.bounds.width ?? 0) - 30, names.count == 3 ? 312 : 218)
        if width > 0 { tabs.bounds.size.width = width; tabGlass.frame = tabs.frame }
    }

    private func setClean(_ value: Bool) {
        clean = value
        scopeButton.isHidden = value || feed.scope == nil
        updateReview()
        layoutVideo()
        tabs.isHidden = value || tabs.numberOfSegments < 2
        tabGlass.isHidden = tabs.isHidden
        info.isHidden = value || current == nil
        rail.isHidden = info.isHidden
        shade.isHidden = value
        layoutInfo()
    }

    private func timeString(_ seconds: Double) -> String {
        let value = Int(max(0, min(seconds, 86400)))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private func syncTime(_ target: Double?) {
        guard preferences.scrub, currentPlayer.isPausedVideo, let (position, duration) = currentPlayer.progress else { return }
        let seconds = target ?? position
        if target == nil { scrubber.value = Float(seconds / duration) }
        seekLeft.text = timeString(seconds)
        seekRight.text = timeString(duration)
        scrubber.accessibilityValue = seekLeft.text
    }

    @objc private func sliderChanged() {
        guard currentPlayer.isPausedVideo, let (_, length) = currentPlayer.progress else { return }
        let target = Double(scrubber.value) * length
        currentPlayer.seek(to: target)
        syncTime(target)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if mini {
            if pagingAnimator == nil { currentPlayer.toggle() }
            return
        }
        guard !clean, preferences.doubleTap, preferences.showLikes, let clip = current else { tap(); return }
        lastBurst = CACurrentMediaTime()
        if !feed.liked(clip, source: sourceMessage(for: clip), reactToShares: preferences.reactToShares) { likeClip() }
        let heart = UIImageView(image: UIImage(systemName: "heart.fill"))
        heart.isUserInteractionEnabled = false
        heart.tintColor = .systemPink
        heart.contentMode = .scaleAspectFit
        heart.bounds.size = CGSize(width: 86, height: 86)
        let location = gesture.location(in: stage)
        heart.center = CGPoint(x: location.x + CGFloat.random(in: -12...12), y: location.y)
        let rotation = CGAffineTransform(rotationAngle: CGFloat.random(in: -0.26...0.26))
        stage.addSubview(heart)
        heart.transform = rotation.scaledBy(x: 0.45, y: 0.45)
        UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.64, initialSpringVelocity: 0, options: []) {
            heart.transform = rotation
        } completion: { _ in
            UIView.animate(withDuration: 0.24, delay: 0.08, options: [.curveEaseOut]) {
                heart.alpha = 0
                heart.center.y -= 32
            } completion: { _ in heart.removeFromSuperview() }
        }
    }

    private func sourceMessage(for clip: PawlyGramClip) -> EngineMessage? {
        if feed.friends { return feed.sender(clip) }
        guard index == 0, let sharedPost, clip.source == sharedPost.url else { return nil }
        return sharedPost.message
    }

    @objc private func jumpToFriend() {
        guard !mini, let clip = current, let message = sourceMessage(for: clip),
              message.id.peerId != context.account.peerId, let openFriendMessage else { return }
        cancelTaps()
        cancelPendingStep()
        returningFromMessage = true
        openFriendMessage(message)
    }

    private var watchCandidate: String?
    private var watchTicks = 0
    private func beginTracking() {
        guard watchTimer == nil else { return }
        watchTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.trackVisible() }
    }

    private func markDisplayedFriend() {
        guard players.count == 3, currentPlayer.hasFrame, let clip = current,
              let key = clip.friendKey ?? (index == 0 && sharedPost?.url == clip.source ? sourceKey : nil) else { return }
        feed.markSeen(key)
    }

    private func trackVisible() {
        if (showing || mini) && UIApplication.shared.applicationState == .active { feed.checkControl() }
        guard players.count == 3 else { return }
        // Duration can arrive after an early pause, before the first frame.
        if showing && activeComments == nil && !mini && !clean && preferences.scrub && seekPanel.isHidden &&
            currentPlayer.isPausedVideo && currentPlayer.progress != nil {
            syncTime(nil)
            layoutInfo()
        }
        guard !feed.reviewing, (mini || showing), !returningFromMessage, UIApplication.shared.applicationState == .active, activeComments == nil, presentedViewController == nil,
              pagingAnimator == nil, pagingOffset == 0, let clip = current,
              currentPlayer.hasFrame, !currentPlayer.isPausedVideo else { watchTicks = 0; viewing.last = nil; return }
        if let id = feed.learningId(clip) { feed.recommendations.noteDisplay(id) }
        if let id = feed.learningId(clip), currentPlayer.advancing {
            viewing.sample(id: id, time: CACurrentMediaTime(), progress: currentPlayer.progress,
                           slide: currentPlayer.visibleSlide, count: clip.photos.count)
            if !viewing.completed && viewing.points >= 3 {
                viewing.completed = true
                let points = viewing.points
                let sample = viewing
                feed.recommendations.record(id) { $0.saveSample(sample); $0.seen = true; $0.watched = max($0.watched, points) }
            }
        } else { viewing.last = nil }
        let key = clip.friendKey ?? (index == 0 && sharedPost?.url == clip.source ? sourceKey : nil)
        let identity = key ?? clip.id
        guard identity != lastWatched else { return }
        if watchCandidate != identity { watchCandidate = identity; watchTicks = 0 }
        watchTicks += 1
        if watchTicks == 2, let key { feed.markSeen(key) }
        guard watchTicks >= 5 else { return }
        lastWatched = identity
        watchTicks = 0
        if preferences.saveHistory { ClipLibrary.record(clip, key: libraryKey) }
    }

    @objc private func libraryAction(_ note: Notification) {
        guard note.object as? String == libraryKey, let command = note.userInfo?["command"] as? String else { return }
        if command == "preferences" {
            updateTabs?()
            let settings = PawlyGramClipsSettings(context: context)
            if settings.chatCovers != preferences.chatCovers {
                preferences.chatCovers = settings.chatCovers
                feed.configureChatCovers(settings.chatCovers)
            }
            if settings.glassTabs != preferences.glassTabs || settings.glassActions != preferences.glassActions {
                preferences.glassTabs = settings.glassTabs
                preferences.glassActions = settings.glassActions
                if isViewLoaded { applyMaterials() }
            }
            if !settings.reactToShares { feed.cancelShareLookups() }
            if !settings.clipsTab { feed.stopWarmup() }
            preferences.reactToShares = settings.reactToShares
            if settings.showShareNotes != preferences.showShareNotes {
                preferences.showShareNotes = settings.showShareNotes
                if isViewLoaded, let clip = current {
                    clearSender()
                    setSender(feed.reviewing ? nil : sourceMessage(for: clip))
                }
            }
            feed.videoCache.configure(megabytes: settings.videoCacheMB)
            if !settings.preload || !settings.startupPreload || settings.videoCacheMB == 0 { feed.stopWarmup() }
            return
        }
        guard let presenter = context.sharedContext.mainWindow?.viewController?.view.window?.rootViewController else { return }
        if command == "rank.reposts" && !feed.hasAccess {
            returnToClips?()
            return
        }
        if command.hasPrefix("rank.") {
            let model = feed.recommendations
            model.whenReady { [weak presenter, weak self] in
                guard let presenter, let self else { return }
                if command == "rank.seen" {
                    let alert = UIAlertController(title: self.tr("Снова показывать просмотренные клипы?", "Show watched clips again?"),
                        message: self.tr("Рекомендации начнутся заново. Ваши интересы, лайки, статистика и скрытые темы сохранятся.", "Restart the feed and keep your scores, statistics, likes and hidden topics."),
                        preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: self.tr("Отмена", "Cancel"), style: .cancel))
                    alert.addAction(UIAlertAction(title: self.tr("Сбросить просмотренные", "Reset watched clips"), style: .default) { _ in
                        model.resetSeen()
                        self.viewing = PGViewing()
                        self.lastWatched = nil
                        self.watchCandidate = nil
                        self.watchTicks = 0
                    })
                    var parent = presenter
                    while let next = parent.presentedViewController { parent = next }
                    parent.present(alert, animated: true)
                    return
                }
                let screen: UIViewController
                if command == "rank.log" { screen = PGJournalScreen(model.monitor.log, russian: self.russian) }
                else if command == "rank.hidden" {
                    var creators = ClipLibrary.creators(key: self.libraryKey, model: model)
                    for clip in self.feed.items {
                        if let id = UInt64(clip.id), let author = model.row(id)?.author, author != 0 {
                            creators[author] = clip.handle
                        }
                    }
                    for id in model.history.hiddenAuthors {
                        creators[id] = model.history.authorNames[id] ?? creators[id] ?? String(id)
                    }
                    screen = PGHiddenScreen(creators: true, names: creators, hidden: model.history.hiddenAuthors, russian: self.russian) { values, hidden in
                        model.setHiddenCreators(values, hidden: hidden)
                    }
                }
                else if command == "rank.hiddenTopics" {
                    var names: [UInt64: String] = [:]
                    for (id, name) in PGTopics.shared?.names ?? [:] {
                        names[UInt64(id)] = name
                    }
                    let hidden = Set(model.history.hiddenTags.map { UInt64($0) })
                    for id in hidden where names[id] == nil { names[id] = "#" + String(id) }
                    screen = PGHiddenScreen(creators: false, names: names, hidden: hidden, russian: self.russian) { values, hidden in
                        model.setHiddenTopics(Set(values.keys.compactMap { UInt16(exactly: $0) }), hidden: hidden)
                    }
                }
                else if command == "rank.stats" {
                    let stats = PGStatsScreen(model: model, russian: self.russian)
                    stats.browse = { [weak self] key, name in
                        self?.browse(PGRanker.Scope(match: .topic(key), title: name))
                    }
                    let chart = TopicDistributionView(context: self.context)
                    stats.drawChart = { parent, values in
                        let animated = chart.superview != nil
                        if !animated { parent.addSubview(chart) }
                        chart.frame = CGRect(x: 0, y: 0, width: 240, height: 200)
                        chart.display(values, animated: animated)
                    }
                    screen = stats
                }
                else { screen = PGInterestScreen(model: model, command: command, russian: self.russian) }
                var parent = presenter
                while let next = parent.presentedViewController { parent = next }
                parent.present(UINavigationController(rootViewController: screen), animated: true)
            }
            return
        }
        if command == "cache" {
            let cache = feed.videoCache
            let size = ByteCountFormatter.string(fromByteCount: Int64(cache.byteCount), countStyle: .memory)
            let message = tr("Фрагменты видео в памяти: \(size). Клипов: \(cache.clipCount).\n\nОчистка также удалит кэш обложек и фото. История просмотров и чаты сохранятся.",
                             "Video chunks in memory: \(size). Clips: \(cache.clipCount).\n\nClearing also removes cached covers and photos. Your watch history and chats will be kept.")
            let alert = UIAlertController(title: tr("Кэш клипов", "Clips cache"), message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: tr("Очистить", "Clear"), style: .destructive) { [weak self] _ in
                self?.releaseCache()
            })
            presenter.present(alert, animated: true)
        } else if command == "reset" {
            let alert = UIAlertController(title: tr("Снова показать клипы друзей?", "Show friends’ clips again?"), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: tr("Сбросить", "Reset"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                UserDefaults.standard.removeObject(forKey: self.libraryKey + ".seen")
                self.resetFriends = true
                self.lastWatched = nil
            })
            presenter.present(alert, animated: true)
        } else if command == "history" {
            let grid = ClipLibrary(key: libraryKey, russian: russian)
            grid.open = openHistoryClip
            presenter.present(UINavigationController(rootViewController: grid), animated: true)
        }
    }

    private func saveToGallery(all: Bool) {
        guard feed.permitted, let clip = current, clip.canSave, sourceMessage(for: clip)?._asMessage().isCopyProtected() != true else { return }
        gallery.save(clip: clip, slide: all ? nil : currentPlayer.visibleSlide, session: feed.details, russian: russian) { [weak self] text in
            self?.notice(text)
        }
    }

    private func browse(_ scope: PGRanker.Scope) {
        requestedScope = scope
        pendingOpen = nil
        if !showing || !feed.hasAccess {
            returnToClips?()
            if showing && !feed.hasAccess { checkClipAccess(explicit: false) }
            return
        }
        requestedScope = nil
        presentSelection(scope)
    }

    private func presentSelection(_ scope: PGRanker.Scope?, submissions: [PGReviewCard] = []) {
        guard selectionGrid == nil, !mini, feed.hasAccess else { return }
        resetStage()
        index = 0
        sharedPost = nil
        sourceKey = nil
        lastWatched = nil
        clearSender()
        refreshing = false
        pullRaw = 0
        tabs.selectedSegmentIndex = 0
        updateRefreshIndicator()
        rail.isHidden = true
        info.isHidden = true
        seekPanel.isHidden = true
        scopeButton.isHidden = true
        let grid = PGClipSelectionGrid(feed: feed, russian: russian)
        selectionGrid = grid
        grid.finished = { [weak self] choice in
            guard let self else { return }
            self.selectionGrid = nil
            guard self.feed.permitted else { self.render(); return }
            guard let choice, let selected = self.feed.items.firstIndex(where: { $0.id == choice }) else {
                self.clearScope()
                return
            }
            self.index = selected
            self.feed.open(at: selected)
            self.render()
        }
        feed.reset(liked: false, friends: !submissions.isEmpty, scope: scope, submissions: submissions)
        let navigation = UINavigationController(rootViewController: grid)
        navigation.overrideUserInterfaceStyle = .dark
        navigation.modalPresentationStyle = .pageSheet
        present(navigation, animated: true)
    }

    @objc private func clearScope() {
        tabs.selectedSegmentIndex = 0
        changeTab()
    }

    private func prepareSoundIcon(_ clip: PawlyGramClip) {
        soundTask?.cancel()
        soundTask = nil
        if soundIcon?.0 != clip.id { soundIcon = nil }
        guard preferences.showMusic, let url = clip.musicCover, soundIcon == nil else { return }
        soundTask = feed.details.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, data.count < 2_000_000, let image = UIImage(data: data),
                  let small = image.preparingThumbnail(of: CGSize(width: 84, height: 84)) else { return }
            DispatchQueue.main.async {
                guard let self, self.current?.id == clip.id, self.preferences.showMusic else { return }
                let rect = CGRect(x: 0, y: 0, width: 28, height: 28)
                let icon = UIGraphicsImageRenderer(size: rect.size).image { _ in
                    UIBezierPath(roundedRect: rect, cornerRadius: 7).addClip()
                    small.draw(in: rect)
                }.withRenderingMode(.alwaysOriginal)
                self.soundIcon = (clip.id, icon)
                self.buttons.last?.menu = self.menu()
            }
        }
        soundTask?.resume()
    }

    private func menu() -> UIMenu {
        let share = UIMenu(options: .displayInline, children: [
            UIAction(title: tr("Поделиться", "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in self?.shareClip() },
            UIAction(title: tr("Скопировать ссылку", "Copy Link"), image: UIImage(systemName: "link")) { [weak self] _ in
                if let self, let clip = self.current { UIPasteboard.general.url = self.feed.shareURL(clip) }
            },
            UIAction(title: tr("Смотреть поверх чатов", "Watch in Chats"), image: UIImage(systemName: "pip.enter")) { [weak self] _ in self?.watchInChats() }
        ])
        let feedback = UIMenu(options: .displayInline, children: [
            UIAction(title: tr("Интересно", "Interesting"), image: UIImage(systemName: "hand.thumbsup")) { [weak self] _ in self?.mark(true) },
            UIAction(title: tr("Неинтересно", "Not Interested"), image: UIImage(systemName: "hand.thumbsdown")) { [weak self] _ in self?.mark(false) }
        ])
        let controls = UIMenu(options: .displayInline, children: [
            UIAction(title: tr("Открыть в TikTok", "Open in TikTok"), image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                guard let url = self?.current?.link else { return }
                UIApplication.shared.open(url)
            },
            UIAction(title: muted ? tr("Включить звук", "Unmute") : tr("Выключить звук", "Mute"), image: UIImage(systemName: muted ? "speaker.wave.2" : "speaker.slash")) { [weak self] _ in
                guard let self else { return }
                self.muted.toggle()
                // Releasing Telegram's audio session interrupts the AVQueuePlayer.
                if !self.muted && self.audioPlayer != nil { self.setAudio(true) }
                self.audioPlayer?.audible = self.sessionActive && !self.muted
                self.currentPlayer.resumeIfExpected()
                self.buttons.last?.menu = self.menu()
            },
            UIAction(title: tr("Чистый экран", "Clear display"), image: UIImage(systemName: "viewfinder")) { [weak self] _ in self?.setClean(true) },
            UIAction(title: tr("Настройки клипов", "Clips settings"), image: UIImage(systemName: "gearshape")) { [weak self] _ in self?.showClipSettings?() }
        ])
        var groups: [UIMenuElement] = [share]
        if !feed.submissions.isEmpty {
            groups.insert(UIAction(title: tr("Все заявки подборки", "View submission grid"),
                image: UIImage(systemName: "square.grid.3x3")) { [weak self] _ in
                guard let self, !self.feed.submissions.isEmpty else { return }
                self.presentSelection(nil, submissions: self.feed.submissions)
            }, at: 0)
        }
        if let clip = current, clip.channelId != nil, !feed.reviewing {
            let payload = "report_" + clip.id
            groups.append(UIAction(title: tr("Пожаловаться на клип", "Report clip"),
                image: UIImage(systemName: "flag")) { [weak self] _ in
                self?.openBotLink?("https://t.me/pawlygrambot?start=" + payload)
            })
        }
        if let clip = current, feed.noDiscussion(clip), !feed.reviewing,
           sourceMessage(for: clip)?._asMessage().isCopyProtected() != true {
            let kind = clip.photos.isEmpty ? "v" : "p"
            let handle = clip.handle.replacingOccurrences(of: ".", with: "-")
            let payload = "clip_\(kind)_\(clip.id)_\(handle)"
            if payload.utf8.count <= 64 {
                groups.insert(UIAction(title: tr("Предложить в рекомендации", "Suggest for the feed"),
                    image: UIImage(systemName: "paperplane")) { [weak self] _ in
                    self?.openBotLink?("https://t.me/pawlygrambot?start=" + payload)
                }, at: 0)
            }
        }
        if preferences.showMusic, let clip = current {
            let fromIndex = UInt64(clip.id).flatMap { feed.recommendations.row($0)?.sound }
            if let sound = clip.musicId.flatMap({ UInt64($0) }) ?? fromIndex, sound > 0 {
                let name = clip.musicTitle ?? tr("Оригинальный звук", "Original sound")
                let icon = soundIcon?.0 == clip.id ? soundIcon?.1 : UIImage(systemName: "music.note")
                let track = UIAction(title: name, image: icon) { [weak self] _ in
                    self?.browse(PGRanker.Scope(match: .sound(sound), title: name))
                }
                let artist = clip.musicArtist ?? tr("Клипы с этим звуком", "Clips with this sound")
                groups.insert(UIMenu(title: artist, options: .displayInline, children: [track]), at: 0)
            }
        }
        if reviewBar.editor.admin, !feed.reviewing, !feed.friends, !feed.likedOnly,
           let clip = current, let mid = clip.channelId, sourceMessage(for: clip) == nil {
            groups.append(UIAction(title: tr("Убрать из рекомендаций", "Unlist from recommendations"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmRemoval(clip, mid: mid)
            })
        }
        if let clip = current, clip.canSave, sourceMessage(for: clip)?._asMessage().isCopyProtected() != true {
            if clip.photos.count > 1 {
                groups.append(UIMenu(title: tr("Сохранить в «Фото»", "Save to Photos"), image: UIImage(systemName: "square.and.arrow.down"), children: [
                    UIAction(title: tr("Текущее фото", "Current photo"), image: UIImage(systemName: "photo")) { [weak self] _ in self?.saveToGallery(all: false) },
                    UIAction(title: tr("Все фото", "All photos") + " (\(clip.photos.count))", image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.saveToGallery(all: true) }
                ]))
            } else {
                let title = clip.photos.isEmpty ? tr("Сохранить видео", "Save video") : tr("Сохранить фото", "Save photo")
                groups.append(UIAction(title: title, image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.saveToGallery(all: true) })
            }
        }
        if let clip = current, let id = feed.learningId(clip), let row = feed.recommendations.row(id) {
            groups.append(feedback)
            let model = feed.recommendations
            var actions: [UIMenuElement] = [
                UIAction(title: tr("Почему этот клип?", "Why this clip?"), image: UIImage(systemName: "info.circle")) { [weak self] _ in
                    guard let self else { return }
                    let alert = UIAlertController(title: self.tr("Почему этот клип?", "Why this clip?"), message: model.why(id, russian: self.russian), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: self.tr("Понятно", "OK"), style: .default))
                    self.present(alert, animated: true)
                }
            ]
            if row.author != 0 {
                let hidden = model.history.hiddenAuthors.contains(row.author)
                let title = hidden ? tr("Вернуть автора", "Unhide creator") : tr("Скрыть автора", "Hide creator")
                actions.append(UIAction(title: title, image: UIImage(systemName: hidden ? "eye" : "eye.slash")) { [weak self] _ in
                    guard let self else { return }
                    model.toggle(author: row.author, handle: clip.handle)
                    self.buttons.last?.menu = self.menu()
                    self.notice(self.tr("Применится при обновлении ленты", "Applies on the next refresh"))
                })
            }
            let topics: [UIMenuElement] = row.tags.compactMap { key in
                guard let name = PGTopics.shared?.names[key] else { return nil }
                let hidden = model.history.hiddenTags.contains(key)
                return UIAction(title: name, state: hidden ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    model.toggle(topic: key)
                    self.buttons.last?.menu = self.menu()
                    self.notice(self.tr("Применится при обновлении ленты", "Applies on the next refresh"))
                }
            }
            if !topics.isEmpty { actions.append(UIMenu(title: tr("Скрыть тему", "Hide topic"), children: topics)) }
            groups.append(UIMenu(options: .displayInline, children: actions))
        }
        groups.append(controls)
        return UIMenu(children: groups)
    }

    private func confirmRemoval(_ clip: PawlyGramClip, mid: Int32) {
        guard current?.id == clip.id, current?.channelId == mid, reviewBar.editor.admin else { return }
        let alert = UIAlertController(title: tr("Убрать из рекомендаций?", "Unlist this clip?"),
            message: tr("Клип @\(clip.handle) исчезнет из рекомендаций после обновления индекса. Пост №\(mid) останется в канале. Для удаления из канала отправьте боту /deletepost \(mid) и подтвердите действие.",
                        "The clip by @\(clip.handle) will leave recommendations after the index updates. Channel post #\(mid) will remain. To delete it, send /deletepost \(mid) to the bot and confirm."),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: tr("Удалить", "Delete"), style: .destructive) { [weak self] _ in
            guard let self, self.current?.id == clip.id, self.current?.channelId == mid else { return }
            self.reviewBar.editor.send("unlist \(mid) \(clip.id)", reply: nil, context: self.context) { [weak self] result in
                guard let self else { return }
                guard result == "deleted" || result == "unlisted" else {
                    self.notice(self.tr("Бот не подтвердил удаление. Проверьте /status", "Deletion not confirmed. Check /status"))
                    return
                }
                self.feed.withdraw(mid)
                self.notice(result == "deleted" ? self.tr("Публикация удалена", "Publication removed") :
                    self.tr("Снято с рекомендаций. Пост остался в канале", "Unlisted. The channel post remains"))
            }
        })
        present(alert, animated: true)
    }

    private func watchInChats() {
        guard !mini, let window = view.window, let scene = window.windowScene, current != nil else { return }
        if pagingAnimator != nil {
            _ = interruptPagingAnimation()
        }
        if abs(pagingOffset) > 0.5 {
            pagingOffset = 0
            layoutSlots()
        }
        if !mini {
            info.alpha = 1
            rail.alpha = 1
            reviewBar.alpha = 1
        }
        mini = true
        seekPanel.isHidden = true
        stopBoost()
        pullRaw = 0
        updateRefreshIndicator()
        let original = stage.convert(stage.bounds, to: window)
        let safe = window.bounds.inset(by: window.safeAreaInsets)
        let width: CGFloat = min(144, max(96, safe.width - 24))
        let height = width * 16 / 9
        let target = CGRect(x: max(safe.minX + 8, safe.maxX - width - 12), y: safe.minY + 52, width: width, height: height)
        let popup = ClipsOverlayWindow(windowScene: scene)
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.frame = window.bounds
        popup.backgroundColor = .clear
        popup.rootViewController = host
        popup.windowLevel = UIWindow.Level(rawValue: window.windowLevel.rawValue + 1)
        overlay = popup
        popup.stage = stage
        popup.isHidden = false
        stage.removeFromSuperview()
        host.view.addSubview(stage)
        stage.frame = original
        stage.transform = .identity
        stage.layer.cornerRadius = 0
        let scaleX = target.width / max(original.width, 1)
        let scaleY = target.height / max(original.height, 1)
        let targetCenter = CGPoint(x: target.midX, y: target.midY)
        UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.stage.center = targetCenter
            self.stage.transform = CGAffineTransform(scaleX: scaleX, y: scaleY)
            self.stage.layer.cornerRadius = 16
        } completion: { [weak self, weak popup] _ in
            guard let self, let popup, self.overlay === popup, self.mini else { return }
            self.stage.transform = .identity
            self.stage.frame = target
            self.stage.layer.cornerRadius = 16
            self.pagingOffset = 0
            self.layoutSlots()
        }
        openChats?()
    }

    private func dockMini(_ safe: CGRect) {
        let target = stage.frame.midX >= safe.midX ? safe.maxX - stage.bounds.width : safe.minX
        UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.stage.frame.origin.x = target
        }
    }

    private func restore() {
        isClosingMini = false
        stage.isUserInteractionEnabled = true
        mini = false
        let popup = overlay
        overlay = nil
        popup?.stage = nil
        popup?.isHidden = true
        stage.layer.removeAllAnimations()
        stage.transform = .identity
        stage.layer.cornerRadius = 0
        displayNode.view.insertSubview(stage, at: 0)
        stage.frame = view.bounds
        pagingOffset = 0
        if !mini {
            seekPanel.alpha = 1
            info.alpha = 1
            rail.alpha = 1
            reviewBar.alpha = 1
        }
        layoutSlots()
    }

    @objc private func expandMini() {
        returnToClips?()
    }

    @objc private func closeMini() {
        restore()
        if !showing { suspend() }
    }
}

// Keep at most 300 recent posts per account. Never persist signed media URLs or chat text.
private final class ClipLibrary: UICollectionViewController, UICollectionViewDelegateFlowLayout {
    struct Record: Codable {
        let link: URL
        let date: Date
        let author: String
    }
    private let key: String
    private let russian: Bool
    var open: ((URL) -> Void)?
    private var groups: [(Date, [Record])] = []
    private let formatter = DateFormatter()
    private static let io = DispatchQueue(label: "PawlyGram.Thumbnails", qos: .utility)

    private static func folder(_ key: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Clips-" + key, isDirectory: true)
    }

    private static func read(_ key: String) -> [Record] {
        guard let data = UserDefaults.standard.data(forKey: key + ".history") else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    // Reuse the account's existing local history. No extra tracking or network requests.
    static func creators(key: String, model: PGRecommendations) -> [UInt64: String] {
        var result: [UInt64: String] = [:]
        for record in read(key) {
            guard let id = UInt64(record.link.lastPathComponent),
                  let author = model.row(id)?.author ?? model.history.events[id]?.author,
                  author != 0, result[author] == nil,
                  let handle = record.link.pathComponents.first(where: { $0.hasPrefix("@") }), handle.count > 1 else { continue }
            result[author] = String(handle.dropFirst())
        }
        return result
    }

    static func record(_ clip: PawlyGramClip, key: String) {
        let link = clip.link
        var entries = read(key).filter { $0.link.lastPathComponent != clip.id }
        entries.insert(Record(link: link, date: Date(), author: clip.author), at: 0)
        let removed = entries.dropFirst(300).map { $0.link.lastPathComponent }
        if let data = try? JSONEncoder().encode(Array(entries.prefix(300))) {
            UserDefaults.standard.set(data, forKey: key + ".history")
        }
        let image = PawlyGramClipCovers.image(for: link.absoluteString)
        let dir = folder(key)
        io.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in removed { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
            let bytes = image?.preparingThumbnail(of: CGSize(width: 210, height: 280))?.jpegData(compressionQuality: 0.72)
            try? bytes?.write(to: dir.appendingPathComponent(link.lastPathComponent), options: .atomic)
        }
    }

    init(key: String, russian: Bool) {
        self.key = key
        self.russian = russian
        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 2
        layout.minimumLineSpacing = 2
        layout.headerReferenceSize = CGSize(width: 1, height: 40)
        super.init(collectionViewLayout: layout)
        formatter.locale = Locale(identifier: russian ? "ru_RU" : "en_US")
        formatter.dateStyle = .medium
        formatter.doesRelativeDateFormatting = true
        for record in Self.read(key) {
            let day = Calendar.current.startOfDay(for: record.date)
            if groups.last?.0 != day { groups.append((day, [])) }
            let index = groups.count - 1
            groups[index].1.append(record)
        }
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = russian ? "История просмотров" : "Watch history"
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeGrid))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .trash, target: self, action: #selector(clearHistory))
        collectionView.backgroundColor = .systemBackground
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "clip")
        collectionView.register(UICollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "day")
        if groups.isEmpty {
            let label = UILabel()
            label.text = russian ? "История пока пуста" : "No clips watched yet"
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            collectionView.backgroundView = label
        }
    }

    @objc private func closeGrid() { dismiss(animated: true) }
    @objc private func clearHistory() {
        let alert = UIAlertController(title: russian ? "Очистить историю?" : "Clear history?", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: russian ? "Отмена" : "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: russian ? "Очистить" : "Clear", style: .destructive) { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.removeObject(forKey: self.key + ".history")
            let dir = Self.folder(self.key)
            Self.io.async { try? FileManager.default.removeItem(at: dir) }
            self.closeGrid()
        })
        present(alert, animated: true)
    }
    override func numberOfSections(in collectionView: UICollectionView) -> Int { groups.count }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { groups[section].1.count }
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let w = floor((collectionView.bounds.width - 4) / 3)
        return CGSize(width: w, height: floor(w * 4 / 3))
    }
    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "day", for: indexPath)
        let label = header.viewWithTag(33) as? UILabel ?? UILabel()
        label.tag = 33
        label.font = .preferredFont(forTextStyle: .headline)
        label.frame = header.bounds.insetBy(dx: 12, dy: 0)
        label.text = formatter.string(from: groups[indexPath.section].0)
        header.addSubview(label)
        return header
    }
    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "clip", for: indexPath)
        let row = groups[indexPath.section].1[indexPath.item]
        let cover = cell.contentView.viewWithTag(34) as? UIImageView ?? UIImageView()
        cover.tag = 34
        cover.backgroundColor = .secondarySystemBackground
        cover.frame = cell.bounds
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.image = PawlyGramClipCovers.image(for: row.link.absoluteString)
        cell.contentView.addSubview(cover)
        let path = Self.folder(key).appendingPathComponent(row.link.lastPathComponent)
        if cover.image == nil {
            Self.io.async { [weak cell, weak collectionView] in
                let image = UIImage(contentsOfFile: path.path)
                DispatchQueue.main.async {
                    guard let cell, collectionView?.indexPath(for: cell) == indexPath else { return }
                    cover.image = image
                }
            }
        }
        let name = cell.contentView.viewWithTag(35) as? UILabel ?? UILabel()
        name.tag = 35
        name.frame = CGRect(x: 0, y: cell.bounds.height - 25, width: cell.bounds.width, height: 25)
        name.textColor = .white
        name.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        name.font = .systemFont(ofSize: 12, weight: .semibold)
        name.text = "  " + row.author
        cell.contentView.addSubview(name)
        return cell
    }
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let url = groups[indexPath.section].1[indexPath.item].link
        let action = open
        dismiss(animated: true) { action?(url) }
    }
}

// Only the visible grid cells request thumbnails. Nothing here is marked seen.
private final class PGClipSelectionGrid: UICollectionViewController, UICollectionViewDelegateFlowLayout {
    private final class Cell: UICollectionViewCell {
        let photo = UIImageView()
        let author = UILabel()
        var task: URLSessionDataTask?
        var key: String?
        override init(frame: CGRect) {
            super.init(frame: frame)
            photo.backgroundColor = .secondarySystemBackground
            photo.contentMode = .scaleAspectFill
            photo.clipsToBounds = true
            author.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            author.font = .systemFont(ofSize: 13, weight: .medium)
            author.textColor = .white
            contentView.addSubview(photo)
            contentView.addSubview(author)
        }
        required init?(coder: NSCoder) { return nil }
        override func prepareForReuse() {
            super.prepareForReuse()
            task?.cancel()
            task = nil
            key = nil
            photo.image = nil
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            photo.frame = contentView.bounds
            let h: CGFloat = author.numberOfLines == 2 ? 42 : 26
            author.frame = CGRect(x: 0, y: max(0, bounds.height - h), width: bounds.width, height: h)
        }
        deinit { task?.cancel() }
    }

    private let feed: PawlyGramClipsFeed
    private let ru: Bool
    private let message = UILabel()
    private let loader = UIActivityIndicatorView(style: .large)
    private var clips: [PawlyGramClip] = []
    private var checkScheduled = false
    private var selection: String?
    var finished: ((String?) -> Void)?

    init(feed: PawlyGramClipsFeed, russian: Bool) {
        self.feed = feed
        ru = russian
        let layout = UICollectionViewFlowLayout()
        layout.minimumLineSpacing = 2
        layout.minimumInteritemSpacing = 2
        super.init(collectionViewLayout: layout)
    }
    required init?(coder: NSCoder) { return nil }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = feed.submissions.isEmpty ? feed.scope?.title : (ru ? "Заявки из репостов" : "Repost submissions")
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        collectionView.register(Cell.self, forCellWithReuseIdentifier: "clip")
        collectionView.backgroundColor = .systemBackground
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .secondaryLabel
        message.textAlignment = .center
        message.numberOfLines = 0
        refreshGrid()
    }

    @objc private func close() { dismiss(animated: true) }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let done = finished
        finished = nil
        done?(selection)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshGrid()
    }

    private lazy var moreButton = UIBarButtonItem(title: nil, style: .plain, target: self, action: #selector(loadMore))
    private let progress = UIActivityIndicatorView(style: .medium)
    private lazy var working = UIBarButtonItem(customView: progress)

    @objc private func loadMore() {
        guard feed.isSelection, !feed.loading, feed.permitted else { return }
        if feed.finishedCatalog {
            // An explicit retry should recheck previously unavailable links.
            feed.reset(liked: false, friends: !feed.submissions.isEmpty, scope: feed.scope, submissions: feed.submissions)
        } else {
            feed.extendSelection()
        }
    }

    private func checkVisibleEnd() {
        guard !checkScheduled, !feed.loading, !feed.failed, !feed.finishedCatalog else { return }
        checkScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer { self.checkScheduled = false }
            guard self.viewIfLoaded?.window != nil, self.finished != nil, self.selection == nil,
                  !self.isBeingDismissed, self.navigationController?.isBeingDismissed != true,
                  self.feed.isSelection else { return }
            self.collectionView.layoutIfNeeded()
            let last = self.collectionView.indexPathsForVisibleItems.map { $0.item }.max()
            if PGRanker.Scope.needsMore(loaded: self.clips.count, lastVisible: last,
                loading: self.feed.loading, finished: self.feed.finishedCatalog, failed: self.feed.failed) {
                self.feed.extendSelection()
            }
        }
    }

    func refreshGrid() {
        guard isViewLoaded else { return }
        guard feed.hasAccess else { close(); return }
        if !feed.permitted && !feed.loading { close(); return }
        let next = feed.items
        let oldCount = clips.count
        let samePrefix = zip(clips, next).allSatisfy { $0.0.id == $0.1.id }
        if next.count != oldCount || !samePrefix {
            let append = samePrefix && oldCount > 0 && next.count > oldCount &&
                collectionView.window != nil && collectionView.numberOfItems(inSection: 0) == oldCount
            clips = next
            if append {
                // Preserve visible cells and their thumbnail requests during pagination.
                UIView.performWithoutAnimation {
                    collectionView.insertItems(at: (oldCount..<next.count).map { IndexPath(item: $0, section: 0) })
                }
            } else {
                collectionView.reloadData()
            }
        }
        let loading = feed.loading
        let finished = feed.finishedCatalog
        let skipped = feed.selectionUnavailable
        let count = clips.count
        if clips.isEmpty && loading {
            collectionView.backgroundView = loader
            loader.startAnimating()
        } else {
            loader.stopAnimating()
            collectionView.backgroundView = clips.isEmpty ? message : nil
            if feed.failed || skipped > 0 {
                message.text = ru ? "Не удалось загрузить клипы.\nПопробуйте ещё раз." : "Couldn't load clips. Please try again."
            } else {
                message.text = ru ? "В этой подборке пока нет доступных клипов" : "No available clips in this selection yet"
            }
        }
        let countText = ru ? "Загружено · \(count)" : "Loaded · \(count)"
        if loading {
            navigationItem.prompt = count == 0 ? (ru ? "Ищем клипы…" : "Finding clips…") : countText
            if count > 0 { progress.startAnimating() }
            navigationItem.rightBarButtonItem = count > 0 ? working : nil
        } else {
            progress.stopAnimating()
            if finished {
                let total = ru ? "Клипов · \(count)" : "Clips · \(count)"
                navigationItem.prompt = skipped == 0 ? total :
                    (ru ? "\(total)   Недоступно · \(skipped)" : "\(total)   Unavailable · \(skipped)")
            } else if feed.failed {
                navigationItem.prompt = ru ? "\(countText)   Загрузка прервана" : "\(countText)   Loading stopped"
            } else {
                navigationItem.prompt = countText
            }
            if finished {
                moreButton.title = ru ? "Повторить" : "Retry"
            } else {
                moreButton.title = feed.failed ? (ru ? "Продолжить" : "Continue") : (ru ? "Ещё" : "More")
            }
            navigationItem.rightBarButtonItem = finished && skipped == 0 && !feed.failed ? nil : moreButton
            checkVisibleEnd()
        }
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { clips.count }
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let columns = max(3, floor(collectionView.bounds.width / 165))
        let width = floor((collectionView.bounds.width + 2) / columns) - 2
        return CGSize(width: max(1, width), height: max(1, floor(width * 4 / 3)))
    }
    override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let rawCell = collectionView.dequeueReusableCell(withReuseIdentifier: "clip", for: indexPath)
        guard let cell = rawCell as? Cell else { return rawCell }
        let clip = clips[indexPath.item]
        let key = clip.link.absoluteString
        cell.key = key
        if let row = feed.submission(clip) {
            let topic = row.suggested.compactMap { PGTopics.shared?.names[$0] }.first ?? (ru ? "Без темы" : "No topic")
            cell.author.numberOfLines = 2
            let status = row.approved ? (ru ? "Одобрено" : "Approved") : (ru ? "Проверка" : "Review")
            cell.author.text = "  " + status + " · №" + String(row.number) + "\n  " + topic
            cell.author.accessibilityLabel = status + ", " + clip.author + ", " + topic
        } else {
            cell.author.numberOfLines = 1
            cell.author.text = "  " + clip.author
            cell.author.accessibilityLabel = clip.author
        }
        cell.setNeedsLayout()
        cell.photo.image = PawlyGramClipCovers.image(for: key)
        if cell.photo.image == nil, let cover = clip.cover {
            cell.task = feed.details.dataTask(with: cover) { [weak cell] data, _, _ in
                guard let data, data.count < 5_000_000, let image = UIImage(data: data),
                      let thumbnail = image.preparingThumbnail(of: CGSize(width: 360, height: 480)) else { return }
                DispatchQueue.main.async {
                    guard let cell, cell.key == key else { return }
                    cell.photo.image = thumbnail
                    PawlyGramClipCovers.save(thumbnail, for: key)
                }
            }
            cell.task?.resume()
        }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        if indexPath.item >= clips.count - 5 { checkVisibleEnd() }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard clips.indices.contains(indexPath.item) else { return }
        selection = clips[indexPath.item].id
        close()
    }
}

import UIKit
import AsyncDisplayKit
import Display
import AccountContext
import TelegramCore
import LocalizedPeerData
import TelegramPresentationData
import SwiftSignalKit
import AvatarNode
import AppBundle
import StickerPackPreviewUI
import SettingsUI
import TextFormat
import TextNodeWithEntities
import EmojiTextAttachmentView
import EmojiStatusComponent
import ComponentFlow
import ChatPresentationInterfaceState

private enum ClipCommentBody {
    case text(String, [MessageTextEntity])
    case sticker(TelegramMediaFile)
}

private enum ClipCommentRow {
    case pending(Int)
    case comment(EngineMessage, Int)
    case moreReplies(EngineMessage.Id)
}

private enum ClipCommentStyle {
    // Opaque foreground colors don't pick up the changing material behind
    // a sheet when UIKit settles it at its large detent or opens the keyboard.
    static let author = UIColor(white: 0.80, alpha: 1)
    static let metadata = UIColor(white: 0.72, alpha: 1)
    static let badgeFill = UIColor(white: 1, alpha: 0.10)

    static let bodyFont = UIFont.systemFont(ofSize: 16.0)
    static let boldFont = UIFont.boldSystemFont(ofSize: 16.0)
    static let italicFont = UIFont.italicSystemFont(ofSize: 16.0)
    static let boldItalicFont: UIFont = {
        let base = UIFont.systemFont(ofSize: 16.0)
        var traits = base.fontDescriptor.symbolicTraits
        traits.insert(.traitBold)
        traits.insert(.traitItalic)
        if let descriptor = base.fontDescriptor.withSymbolicTraits(traits) {
            return UIFont(descriptor: descriptor, size: 16.0)
        }
        return base
    }()
    static let fixedFont = UIFont.monospacedSystemFont(ofSize: 15.0, weight: .regular)

    static let heartWidth: CGFloat = 60.0
    static let topInset: CGFloat = 9.0
    static let replyButtonHeight: CGFloat = 34.0

    static func avatarSize(depth: Int) -> CGFloat {
        return depth > 0 ? 26.0 : 36.0
    }

    static func avatarX(depth: Int) -> CGFloat {
        return depth > 0 ? 62.0 : 16.0
    }

    static func textX(depth: Int) -> CGFloat {
        return avatarX(depth: depth) + avatarSize(depth: depth) + (depth > 0 ? 8.0 : 10.0)
    }

    static func textY(depth: Int) -> CGFloat {
        return topInset + 18.0 + 3.0
    }

    static func stickerSize(depth: Int) -> CGFloat {
        return depth > 0 ? 84.0 : 112.0
    }

    static func textWidth(totalWidth: CGFloat, depth: Int, showHeart: Bool) -> CGFloat {
        let trailing: CGFloat = 16.0
        return max(60.0, totalWidth - textX(depth: depth) - trailing)
    }

    static func rowHeight(bodyHeight: CGFloat, depth: Int, actionable: Bool) -> CGFloat {
        let contentBottom = textY(depth: depth) + bodyHeight
        let avatarBottom = topInset + avatarSize(depth: depth)
        if actionable {
            return max(avatarBottom + 8.0, contentBottom + 1.0 + replyButtonHeight + (depth > 0 ? 0 : 2))
        }
        return max(avatarBottom + 8.0, contentBottom + 8.0)
    }
}

private final class ClipCommentTextContent {
    let layout: TextNodeLayout
    private let arguments: TextNodeLayoutArguments
    private var prepared: ((TextNodeWithEntities.Arguments?) -> TextNodeWithEntities)?

    init(arguments: TextNodeLayoutArguments) {
        self.arguments = arguments
        let (layout, apply) = TextNodeWithEntities.asyncLayout(nil)(arguments)
        self.layout = layout
        self.prepared = apply
    }

    func makeNode(_ rendering: TextNodeWithEntities.Arguments) -> TextNodeWithEntities {
        // Each apply closure captures ONE TextNode. During a table update the old
        // and new cells can coexist. Never move a node between those cells.
        let apply = prepared ?? TextNodeWithEntities.asyncLayout(nil)(arguments).1
        prepared = nil
        return apply(rendering)
    }
}

private final class ClipCommentCell: UITableViewCell {
    private let avatar = AvatarNode(font: .systemFont(ofSize: 14, weight: .medium))
    private let moderationAvatar = UIImageView(image: UIImage(named: "PawlyCoral") ?? PawlyGramSupportBadge.poster)
    private let moderationCheck = UIImageView(image: PawlyGramClipsController.blueCheck)
    private let authorButton = UIButton(type: .custom)
    private let supporter = PawlyGramSupportBadge(frame: .zero)
    private var profileStatus: ComponentHostView<Empty>?
    private let relation = UILabel()
    var relationPeer: EnginePeer.Id?
    var explainBadge: ((String) -> Void)?
    @objc private func badgeTapped() {
        if let text = relation.text, !relation.isHidden { explainBadge?(text) }
    }
    func badge(_ text: String?) {
        relation.text = text
        relation.isHidden = text?.isEmpty != false
        relation.invalidateIntrinsicContentSize()
        relation.setNeedsDisplay()
        setNeedsLayout()
    }
    private let replyButton = UIButton(type: .system)
    private let heartButton = UIButton(type: .custom)
    let ageLabel = UILabel()
    private(set) var voiceRow: ClipVoiceRow?
    private var textNode: TextNodeWithEntities?
    private var textContent: ClipCommentTextContent?
    private var stickerView: EmojiTextAttachmentView?
    private var depth: Int = 0
    private var actionable: Bool = false
    private var heart: ClipHeart?

    var onProfile: (() -> Void)?
    var onSticker: (() -> Void)?
    @objc private func stickerTapped() { onSticker?() }
    var onReply: (() -> Void)?
    var onLike: (() -> Void)?

    var sponsorPeer: EnginePeer.Id? {
        return supporter.isHidden ? nil : relationPeer
    }

    private func renderStatus(context: AccountContext, peer: EnginePeer) {
        let symbol: EmojiStatusComponent.Content
        var particles: UIColor?
        let blue = UIColor(red: 0.35, green: 0.72, blue: 1.0, alpha: 1)
        if let status = peer.emojiStatus, status.expirationDate.map({ TimeInterval($0) > Date().timeIntervalSince1970 }) ?? true {
            symbol = .animation(content: .customEmoji(fileId: status.fileId), size: CGSize(width: 28, height: 28),
                                placeholderColor: UIColor(white: 1.0, alpha: 0.1), themeColor: blue, loopMode: .count(2))
            if let color = status.color, !UIAccessibility.isReduceMotionEnabled {
                particles = UIColor(rgb: UInt32(bitPattern: color))
            }
        } else if peer.isPremium {
            symbol = .premium(color: blue)
        } else {
            return
        }
        let statusView = ComponentHostView<Empty>()
        statusView.isUserInteractionEnabled = false
        let component = EmojiStatusComponent(
            context: context, animationCache: context.animationCache, animationRenderer: context.animationRenderer,
            content: symbol, particleColor: particles,
            isVisibleForAnimations: context.sharedContext.energyUsageSettings.loopEmoji && !UIAccessibility.isReduceMotionEnabled,
            action: nil
        )
        _ = statusView.update(transition: .immediate, component: AnyComponent(component), environment: {},
                              containerSize: CGSize(width: 18, height: 18))
        contentView.addSubview(statusView)
        profileStatus = statusView
    }

    private var storyLabel = ""
    private var storyList: PeerExpiringStoryListContext?
    private let storyUpdates = MetaDisposable()
    var openStories: (() -> Void)?

    deinit { storyUpdates.dispose() }

    func stopStories() {
        storyUpdates.set(nil)
        storyList = nil
        openStories = nil
        if avatar.storyStats != nil { setRing(nil) }
    }

    private func setRing(_ stats: AvatarNode.StoryStats?) {
        avatar.view.isAccessibilityElement = stats != nil
        avatar.view.accessibilityTraits = .button
        avatar.view.accessibilityLabel = stats == nil ? nil : storyLabel
        avatar.setStoryStats(storyStats: stats, presentationParams: AvatarNode.StoryPresentationParams(
            colors: AvatarNode.Colors(theme: defaultDarkColorPresentationTheme),
            lineWidth: depth == 0 ? 1.8 : 1.5, inactiveLineWidth: 1.0
        ), transition: .immediate)
    }

    func observeStories(_ list: PeerExpiringStoryListContext, peer: EnginePeer.Id, open: @escaping () -> Void) {
        guard sponsorPeer == peer else { return }
        openStories = open
        storyList = list
        storyUpdates.set((list.state |> deliverOnMainQueue).start(next: { [weak self, weak list] state in
            guard let self, let list, self.storyList === list, self.sponsorPeer == peer else { return }
            self.setRing(state.items.isEmpty ? nil : AvatarNode.StoryStats(
                totalCount: state.items.count, unseenCount: state.unseenCount,
                hasUnseenCloseFriendsItems: state.hasUnseenCloseFriends, hasLiveItems: state.hasLiveItems))
        }))
    }

    @objc private func avatarTapped() {
        if sponsorPeer != nil, let openStories, let stats = avatar.storyStats, stats.totalCount > 0 {
            openStories()
        } else {
            profileTapped()
        }
    }

    @objc private func profileTapped() {
        onProfile?()
    }

    @objc private func replyTapped() {
        onReply?()
    }

    @objc private func likeTapped() {
        onLike?()
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        contentView.clipsToBounds = true

        ageLabel.font = .systemFont(ofSize: 13)
        ageLabel.textColor = ClipCommentStyle.metadata
        contentView.addSubview(ageLabel)

        avatar.view.isUserInteractionEnabled = true
        avatar.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(avatarTapped)))
        contentView.addSubview(avatar.view)
        moderationAvatar.contentMode = .scaleAspectFill
        moderationAvatar.backgroundColor = .systemRed
        moderationAvatar.clipsToBounds = true
        moderationAvatar.isUserInteractionEnabled = true
        moderationAvatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(profileTapped)))
        contentView.addSubview(moderationAvatar)
        contentView.addSubview(moderationCheck)

        authorButton.contentHorizontalAlignment = .left
        authorButton.titleLabel?.lineBreakMode = .byTruncatingTail
        authorButton.titleLabel?.font = .systemFont(ofSize: 14.0, weight: .medium)
        authorButton.addTarget(self, action: #selector(profileTapped), for: .touchUpInside)
        contentView.addSubview(authorButton)
        relation.font = .systemFont(ofSize: 11, weight: .medium)
        contentView.addSubview(supporter)
        relation.textColor = ClipCommentStyle.author
        relation.backgroundColor = ClipCommentStyle.badgeFill
        relation.isUserInteractionEnabled = true
        relation.accessibilityTraits = .button
        relation.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(badgeTapped)))
        relation.adjustsFontSizeToFitWidth = true
        relation.minimumScaleFactor = 0.85
        relation.layer.cornerRadius = 5
        relation.clipsToBounds = true
        relation.textAlignment = .center
        contentView.addSubview(relation)

        replyButton.titleLabel?.font = .systemFont(ofSize: 13.0, weight: .semibold)
        replyButton.titleLabel?.adjustsFontSizeToFitWidth = true
        replyButton.titleLabel?.minimumScaleFactor = 0.83
        replyButton.contentHorizontalAlignment = .left
        replyButton.setTitleColor(ClipCommentStyle.metadata, for: .normal)
        replyButton.addTarget(self, action: #selector(replyTapped), for: .touchUpInside)
        contentView.addSubview(replyButton)

        heartButton.imageView?.contentMode = .scaleAspectFit
        heartButton.titleLabel?.font = .systemFont(ofSize: 12.0, weight: .medium)
        heartButton.titleLabel?.adjustsFontSizeToFitWidth = true
        heartButton.titleLabel?.minimumScaleFactor = 0.7
        heartButton.contentHorizontalAlignment = .trailing
        heartButton.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 17, weight: .regular), forImageIn: .normal)
        heartButton.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        contentView.addSubview(heartButton)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private func clearContent() {
        stopStories()
        layer.removeAnimation(forKey: "clipDeletion")
        heartButton.imageView?.layer.removeAnimation(forKey: "reaction")
        ageLabel.text = nil
        voiceRow?.stop()
        voiceRow?.removeFromSuperview()
        voiceRow = nil
        textNode?.textNode.view.removeFromSuperview()
        textNode = nil
        textContent = nil
        stickerView?.removeFromSuperview()
        stickerView = nil
        profileStatus?.removeFromSuperview()
        profileStatus = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        supporter.configureUser(nil, russian: false)
        clearContent()
        onSticker = nil
        onProfile = nil
        onReply = nil
        onLike = nil
        heart = nil
        depth = 0
        actionable = false
    }

    func animateHeart() {
        let scale = CAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [0.85, 1.28, 0.96, 1.0]
        scale.duration = 0.28
        heartButton.imageView?.layer.add(scale, forKey: "reaction")
    }

    func showHeart(_ value: ClipHeart) {
        heart = value
        heartButton.tintColor = value.liked ? .systemPink : ClipCommentStyle.metadata
        heartButton.setTitleColor(heartButton.tintColor, for: .normal)
        let icon = UIImage(systemName: value.liked ? "heart.fill" : "heart", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular, scale: .medium))
        heartButton.setImage(icon?.withRenderingMode(.alwaysTemplate), for: .normal)
        heartButton.setTitle(value.count > 0 ? " " + String(value.count) : nil, for: .normal)
        heartButton.accessibilityValue = String(value.count)
        heartButton.accessibilityTraits = value.liked ? [.button, .selected] : .button
    }

    func display(context: AccountContext, peer: EnginePeer?, name: String, depth: Int, russian: Bool, textContent: ClipCommentTextContent?, stickerFile: TelegramMediaFile?, heart: ClipHeart?, actionable: Bool, moderation: Bool = false) {
        onSticker = nil
        onProfile = nil
        onReply = nil
        onLike = nil
        clearContent()
        self.depth = depth
        self.actionable = actionable
        self.heart = actionable ? heart : nil

        let theme = defaultDarkColorPresentationTheme
        let avatarSize = ClipCommentStyle.avatarSize(depth: depth)
        avatar.frame = CGRect(x: ClipCommentStyle.avatarX(depth: depth), y: ClipCommentStyle.topInset, width: avatarSize, height: avatarSize)
        avatar.view.isHidden = moderation
        moderationAvatar.isHidden = !moderation
        moderationCheck.isHidden = !moderation
        avatar.setPeer(context: context, theme: theme, peer: moderation ? nil : peer, displayDimensions: CGSize(width: avatarSize, height: avatarSize))
        avatar.view.isUserInteractionEnabled = peer != nil
        storyLabel = (russian ? "Истории, " : "Stories, ") + name

        if supporter.configure(moderation ? nil : peer?.id, russian: russian, style: .comment), let peer {
            renderStatus(context: context, peer: peer)
        }
        explainBadge = nil
        relationPeer = peer?.id
        badge(nil)
        authorButton.setTitle(name, for: .normal)
        authorButton.setTitleColor(ClipCommentStyle.author, for: .normal)
        authorButton.setTitleColor(ClipCommentStyle.author, for: .disabled)
        authorButton.isEnabled = peer != nil
        authorButton.accessibilityLabel = name

        replyButton.setTitle(russian ? "Ответить" : "Reply", for: .normal)
        heartButton.accessibilityLabel = russian ? "Нравится" : "Like"
        if let heart = self.heart {
            showHeart(heart)
        } else {
            heartButton.setImage(nil, for: .normal)
            heartButton.setTitle(nil, for: .normal)
        }

        if let textContent = textContent {
            let node = textContent.makeNode(TextNodeWithEntities.Arguments(
                context: context,
                cache: context.animationCache,
                renderer: context.animationRenderer,
                placeholderColor: UIColor(white: 1.0, alpha: 0.1),
                attemptSynchronous: true
            ))
            node.textNode.displaysAsynchronously = false
            node.textNode.frame = CGRect(x: ClipCommentStyle.textX(depth: depth), y: ClipCommentStyle.textY(depth: depth), width: textContent.layout.size.width, height: textContent.layout.size.height)
            node.visibilityRect = CGRect(origin: .zero, size: textContent.layout.size)
            node.textNode.isUserInteractionEnabled = false
            let view = node.textNode.view
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            view.isOpaque = false
            contentView.insertSubview(view, at: 0)
            self.textNode = node
            self.textContent = textContent
        } else if let file = stickerFile, file.isVoice {
            let row = ClipVoiceRow(context: context, file: file)
            voiceRow = row
            contentView.addSubview(row)
        } else if let stickerFile = stickerFile {
            let size = ClipCommentStyle.stickerSize(depth: depth)
            let view = EmojiTextAttachmentView(
                context: context,
                userLocation: .other,
                emoji: ChatTextInputTextCustomEmojiAttribute(
                    interactivelySelectedFromPackId: nil,
                    fileId: stickerFile.fileId.id,
                    file: stickerFile
                ),
                file: stickerFile,
                cache: context.animationCache,
                renderer: context.animationRenderer,
                placeholderColor: UIColor(white: 1.0, alpha: 0.1),
                pointSize: CGSize(width: size, height: size)
            )
            view.isUserInteractionEnabled = actionable
            view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(stickerTapped)))
            contentView.insertSubview(view, at: 0)
            self.stickerView = view
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = contentView.bounds.width
        let depth = self.depth
        let avatarSize = ClipCommentStyle.avatarSize(depth: depth)
        let avatarX = ClipCommentStyle.avatarX(depth: depth)
        let textX = ClipCommentStyle.textX(depth: depth)
        let textY = ClipCommentStyle.textY(depth: depth)
        let showHeart = actionable && heart != nil
        let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: showHeart)

        avatar.frame = CGRect(x: avatarX, y: ClipCommentStyle.topInset, width: avatarSize, height: avatarSize)
        moderationAvatar.frame = avatar.frame
        moderationAvatar.layer.cornerRadius = avatarSize / 2
        let badgeSize = relation.sizeThatFits(CGSize(width: 120, height: 24))
        let badgeWidth: CGFloat = relation.isHidden ? 0 : max(40, ceil(badgeSize.width) + 12)
        let statusWidth: CGFloat = profileStatus == nil ? 0 : 20
        let supportWidth: CGFloat = moderationCheck.isHidden ? (supporter.isHidden ? 0 : 23 + statusWidth) : 20
        let authorWidth = max(0, min(ceil(authorButton.intrinsicContentSize.width), textWidth - badgeWidth - 5 - supportWidth))
        authorButton.frame = CGRect(x: textX, y: ClipCommentStyle.topInset, width: authorWidth, height: 18.0)
        moderationCheck.frame = CGRect(x: authorButton.frame.maxX + 3, y: authorButton.frame.minY + 1, width: 16, height: 16)
        profileStatus?.frame = CGRect(x: authorButton.frame.maxX + 3, y: authorButton.frame.minY, width: 18, height: 18)
        supporter.frame = CGRect(x: authorButton.frame.maxX + 4 + statusWidth, y: authorButton.frame.minY - 1, width: 20, height: 20)
        relation.frame = CGRect(x: authorButton.frame.maxX + supportWidth + 5, y: authorButton.frame.minY, width: badgeWidth, height: 18)
        contentView.bringSubviewToFront(relation)
        contentView.bringSubviewToFront(supporter)

        var bodyBottom = textY
        if let textContent = textContent, let textNode = textNode {
            let size = textContent.layout.size
            let view = textNode.textNode.view
            view.frame = CGRect(x: textX, y: textY, width: size.width, height: size.height)
            textNode.visibilityRect = CGRect(x: 0.0, y: 0.0, width: size.width, height: size.height)
            bodyBottom = textY + size.height
        } else if let voiceRow {
            voiceRow.frame = CGRect(x: textX, y: textY, width: min(265, textWidth), height: 50)
            bodyBottom = textY + 50
        } else if let stickerView = stickerView {
            let size = ClipCommentStyle.stickerSize(depth: depth)
            stickerView.frame = CGRect(x: textX, y: textY, width: size, height: size)
            bodyBottom = textY + size
        }

        replyButton.isHidden = !actionable
        let ageWidth = min(moderationAvatar.isHidden ? 90 : textWidth, ceil(ageLabel.sizeThatFits(bounds.size).width))
        ageLabel.frame = CGRect(x: textX, y: bodyBottom + 1, width: ageWidth, height: ClipCommentStyle.replyButtonHeight)
        replyButton.frame = CGRect(x: textX + ageWidth + 12, y: bodyBottom + 1, width: min(96, max(0, textWidth - ageWidth - 68)), height: ClipCommentStyle.replyButtonHeight)
        heartButton.isHidden = !showHeart
        heartButton.frame = CGRect(x: width - ClipCommentStyle.heartWidth - 16, y: bodyBottom - 3, width: ClipCommentStyle.heartWidth, height: 40)
    }
}

// Read replies by channel post. Only write to the matching group thread
// returned by Telegram, never to the channel or the group's general chat.
final class PawlyGramClipComments: UIViewController, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private let context: AccountContext
    private let hearts: ClipHeartWriter
    private var reactions: [EngineMessage.Id: ClipHeart] = [:]
    private var replyTarget: EngineMessage.Id?
    private var replyName: String?
    private var accountPeer: EnginePeer?
    private var pendingMedia: TelegramMediaFile?
    private var pendingTarget: EngineMessage.Id?
    private lazy var emptyLabel: UILabel = {
        let label = UILabel()
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.text = tr("Оставьте первый комментарий", "Be the first to comment")
        return label
    }()
    var openProfile: ((EnginePeer) -> Void)?
    var openModerationBot: (() -> Void)?
    var openStories: ((EnginePeer.Id) -> Void)?
    // Only visible supporter rows retain a list. Repeated comments from one
    // person share Telegram's visibility-filtered list and read state.
    private final class StorySource {
        weak var list: PeerExpiringStoryListContext?
        init(_ value: PeerExpiringStoryListContext) { list = value }
    }
    private var storySources: [EnginePeer.Id: StorySource] = [:]
    private let postId: EngineMessage.Id
    private let russian: Bool
    private let table = UITableView(frame: .zero, style: .plain)
    private let feedback = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIRefreshControl()
    private let resolve = MetaDisposable()
    private let slowmodeData = MetaDisposable()
    private let slowmodeRefresh = MetaDisposable()
    private var slowmodeTick: DispatchWorkItem?
    private var slowmodeInterval: Int32 = 0
    private var slowmodeUntil: Int32 = 0
    private let slowmodeNote = UILabel()
    private weak var voiceSend: UIButton?
    private var remainingWait: Int32 {
        max(0, slowmodeUntil - Int32(Date().timeIntervalSince1970))
    }
    private let history = MetaDisposable()
    private let inputRow = UIView()
    private var voiceDraft: UIStackView?
    private let localEmojiNote = UILabel()
    private var root: EngineMessage.Id?
    private var comments: [EngineMessage] = []
    var knownShares = Set<EnginePeer.Id>()
    var foundShare: ((EnginePeer.Id) -> Void)?
    var log: ((String) -> Void)?
    private let relationshipReads = DisposableSet()
    private var checkedContacts = Set<EnginePeer.Id>()
    private var relationships = [EnginePeer.Id: String]()
    private var displayRows: [ClipCommentRow] = []
    private var expandedParents = Set<EngineMessage.Id>()
    private var total: Int
    private var loading = false
    private var more = false
    private var automaticPagesLeft = 0
    private var posting = false
    private var pendingText: String?
    private var pendingEntities: [MessageTextEntity] = []
    private var deleted = Set<EngineMessage.Id>()
    private var menuVisible = false
    private var pendingMenuAction: (() -> Void)?
    private var retryThread = false
    private var retryPage = false
    var updatedCount: ((Int) -> Void)?

    var audioFocus: ((Bool) -> Void)?
    var standardKeyboardHeight: (() -> CGFloat?)?
    private weak var playing: ClipVoiceRow?
    private var recording = false
    private var filters: PawlyGramClipsSettings
    private var popularFirst: Bool { filters.popularFirst }
    private var mayDeleteInDiscussion = false
    private var ranking: [EngineMessage.Id: Int] = [:]
    private var stickerPresentation: PresentationContext?
    private var threadCounts: [EngineMessage.Id: Int] = [:]
    private lazy var composer: ClipComposer = {
        let panel = ClipComposer(context: context, peer: postId.peerId, placeholder: tr("Добавить комментарий…", "Add a comment…"))
        panel.standardKeyboardHeight = standardKeyboardHeight
        panel.applyKeyboardLayout = { [weak self] in self?.view.layoutIfNeeded() }
        panel.send = { [weak self] in self?.submit() }
        panel.media = { [weak self] file, voice in self?.sendMedia(file, voice: voice) }
        panel.preview = { [weak self] file in self?.previewRecording(file) }
        panel.onChange = { [weak self] in self?.updateSend() }
        panel.presentPanel = { [weak self] screen in self?.presentAboveSheet(screen) }
        panel.navigation = { [weak self] in self?.telegramNavigation?() }
        panel.error = { [weak self] ru, en in
            guard let self else { return }
            self.show(self.tr(ru, en))
        }
        panel.voiceFocus = { [weak self] busy in
            guard let self else { return }
            self.recording = busy
            if busy { self.playing?.stop() }
            self.table.isUserInteractionEnabled = !busy
            self.navigationController?.isModalInPresentation = busy
            self.updateNavigation()
            self.audioFocus?(busy)
        }
        return panel
    }()

    var telegramNavigation: (() -> NavigationController?)?
    private var composerHeight: NSLayoutConstraint?
    private let premiumCheck = MetaDisposable()
    private let emojiLookup = MetaDisposable()
    private var premium = false
    private var pendingState: ChatTextInputState?
    private var localDecoration: (String, [MessageTextEntity], Int32)?
    private var initialBatch: Promise<([EngineMessage], Int32)?>?
    private static var drafts: [String: (ChatTextInputState, EngineMessage.Id?, String?)] = [:]
    private static var decorations: [String: (String, [MessageTextEntity])] = [:]
    private var draftKey: String { String(describing: context.account.id) + "." + String(describing: postId) }
    private func persistDraft() {
        let state = pendingState ?? composer.inputTextState
        if Self.drafts.count >= 30, let old = Self.drafts.keys.first { Self.drafts.removeValue(forKey: old) }
        Self.drafts[draftKey] = state.isEmpty ? nil : (state, replyTarget, replyName)
    }

    private func presentAboveSheet(_ screen: ViewController) {
        guard let container = navigationController?.presentationController?.containerView, let window = view.window else { return }
        let presentation = stickerPresentation ?? PresentationContext()
        stickerPresentation = presentation
        presentation.view = container
        presentation.controllersUpdated = { [weak self, weak presentation] list in
            guard list.isEmpty, let self, self.stickerPresentation === presentation else { return }
            presentation?.view = nil
            self.stickerPresentation = nil
        }
        let metrics = DeviceMetrics(screenSize: window.bounds.size, scale: window.traitCollection.displayScale, statusBarHeight: window.safeAreaInsets.top, onScreenNavigationHeight: window.safeAreaInsets.bottom)
        presentation.containerLayoutUpdated(ContainerViewLayout(size: container.bounds.size, metrics: LayoutMetrics(), deviceMetrics: metrics, intrinsicInsets: .zero, safeInsets: container.safeAreaInsets, reservedCorners: .none, division: nil, additionalInsets: .zero, statusBarHeight: window.safeAreaInsets.top, inputHeight: nil, inputHeightIsInteractivellyChanging: false, inVoiceOver: UIAccessibility.isVoiceOverRunning, presentedInFormSheet: true), transition: .immediate)
        presentation.present(screen, on: .root, completion: {})
    }

    private func openPack(_ file: TelegramMediaFile) {
        guard !recording else { return }
        for attribute in file.attributes {
            let reference: StickerPackReference?
            switch attribute {
            case let .Sticker(_, pack, _): reference = pack
            case let .CustomEmoji(_, _, _, pack): reference = pack
            default: continue
            }
            guard let reference else { continue }
            composer.dismissInput()
            let controller = StickerPackScreen(context: context, mainStickerPack: reference, stickerPacks: [reference], previewIconFile: file, parentNavigationController: telegramNavigation?())
            presentAboveSheet(controller)
            return
        }
        show(tr("У стикера нет доступного набора", "No sticker pack available"))
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stickerPresentation?.view = nil
        stickerPresentation = nil
        composer.cancelVoice()
        playing?.stop()
        audioFocus?(false)
        persistDraft()
    }

    private func draft() -> (String, [MessageTextEntity])? {
        let value = composer.inputTextState.inputText
        let text = value.string as NSString
        let full = NSRange(location: 0, length: text.length)
        let first = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: [], range: full)
        let last = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards, range: full)
        guard first.location != NSNotFound, last.location != NSNotFound else { return nil }
        let range = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        var entities: [MessageTextEntity] = []
        value.enumerateAttribute(ChatTextInputAttributes.customEmoji, in: range) { attribute, span, _ in
            guard let emoji = attribute as? ChatTextInputTextCustomEmojiAttribute else { return }
            if let file = emoji.file { self.emojiFiles[file.fileId] = file }
            let start = span.location - range.location
            entities.append(MessageTextEntity(range: start ..< (start + span.length), type: .CustomEmoji(stickerPack: nil, fileId: emoji.fileId)))
        }
        return (text.substring(with: range), entities)
    }

    private func resolveEmoji(_ messages: [EngineMessage]) {
        var ids = Set<Int64>()
        for message in messages {
            if case let .text(_, entities) = body(for: message) {
                for entity in entities {
                    if case let .CustomEmoji(_, fileId) = entity.type { ids.insert(fileId) }
                }
            }
        }
        ids.subtract(emojiFiles.values.map { $0.fileId.id })
        guard !ids.isEmpty else { return }
        emojiLookup.set((context.engine.stickers.resolveInlineStickers(fileIds: Array(ids.prefix(100)))
        |> deliverOnMainQueue).start(next: { [weak self] files in
            guard let self, !files.isEmpty else { return }
            for file in files.values { self.emojiFiles[file.fileId] = file }
            self.textCache.removeAll()
            self.table.reloadData()
        }))
    }

    private var emojiFiles: [EngineMedia.Id: TelegramMediaFile] = [:]
    private var textCache: [String: ClipCommentTextContent] = [:]
    private var lastLayoutWidth: CGFloat = 0.0

    init(context: AccountContext, hearts: ClipHeartWriter, postId: EngineMessage.Id, count: Int, russian: Bool) {
        self.context = context
        self.hearts = hearts
        self.filters = PawlyGramClipsSettings(context: context)
        self.postId = postId
        self.total = count
        self.russian = russian
        super.init(nibName: nil, bundle: nil)
        title = tr("Комментарии", "Comments")
    }

    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        tracker?.invalidate()
        liveRequest.dispose()
        liveArrivals.dispose()
        liveRemovals.dispose()
        liveTick?.cancel()
        relationshipReads.dispose()
        resolve.dispose()
        slowmodeData.dispose()
        slowmodeRefresh.dispose()
        slowmodeTick?.cancel()
        history.dispose()
        premiumCheck.dispose()
        emojiLookup.dispose()
    }

    private func tr(_ ru: String, _ en: String) -> String {
        return russian ? ru : en
    }

    var glass: Bool { filters.glassComments && !UIAccessibility.isReduceTransparencyEnabled }
    var liftVideo: Bool { filters.liftVideo }
    static let compactFraction: CGFloat = 0.67
    static let canvas = UIColor(white: 0.108, alpha: 1)
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.overrideUserInterfaceStyle = .dark
        if !glass {
            view.backgroundColor = Self.canvas
        } else if #available(iOS 26.0, *) {
            // A standard system background lets the page sheet provide its own
            // continuous glass at the short detent and material at full height.
            view.backgroundColor = .secondarySystemBackground
        } else {
            view.isOpaque = false
            view.backgroundColor = .clear
            let backdrop = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
            backdrop.frame = view.bounds
            backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backdrop.isUserInteractionEnabled = false
            view.insertSubview(backdrop, at: 0)
        }
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeSheet))
        NotificationCenter.default.addObserver(self, selector: #selector(supportersChanged), name: PawlyGramSupporters.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        table.isOpaque = false
        table.backgroundColor = .clear
        if #available(iOS 26.0, *), glass {
            // The table already starts below the title and ends above the composer.
            table.topEdgeEffect.isHidden = true
            table.bottomEdgeEffect.isHidden = true
        }
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .interactive
        let tapBackground = UITapGestureRecognizer(target: self, action: #selector(clearBackgroundReply(_:)))
        tapBackground.cancelsTouchesInView = false
        tapBackground.delegate = self
        table.addGestureRecognizer(tapBackground)
        table.contentInsetAdjustmentBehavior = .never
        table.estimatedRowHeight = 72.0
        table.rowHeight = 72.0
        table.contentInset.bottom = 6
        table.register(ClipCommentCell.self, forCellReuseIdentifier: "Comment")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "More")
        table.refreshControl = refresh
        refresh.addTarget(self, action: #selector(reload), for: .valueChanged)

        feedback.titleLabel?.font = .systemFont(ofSize: 14.0)
        feedback.titleLabel?.numberOfLines = 1
        feedback.titleLabel?.adjustsFontSizeToFitWidth = true
        feedback.titleLabel?.minimumScaleFactor = 0.75
        feedback.contentHorizontalAlignment = .center
        feedback.setTitleColor(.systemBlue, for: .normal)
        feedback.addTarget(self, action: #selector(retry), for: .touchUpInside)
        feedback.isHidden = true

        inputRow.backgroundColor = .clear
        inputRow.addSubview(composer)
        composerHeight = inputRow.heightAnchor.constraint(equalToConstant: 56)
        composerHeight?.isActive = true
        premiumCheck.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
        |> deliverOnMainQueue).start(next: { [weak self] peer in
            self?.accountPeer = peer
            self?.premium = peer?.isPremium == true
            if self?.pendingText != nil { self?.table.reloadData() }
            self?.updateSend()
         }))
        if let saved = Self.drafts[draftKey] {
            composer.restore(saved.0)
            replyTarget = saved.1
            replyName = saved.2
        }
        localEmojiNote.text = tr("Без Premium другим отправятся обычные эмодзи", "Without Premium, others will see standard emoji")
        localEmojiNote.font = .preferredFont(forTextStyle: .caption1)
        localEmojiNote.textColor = .secondaryLabel
        localEmojiNote.textAlignment = .center
        localEmojiNote.numberOfLines = 0
        localEmojiNote.isHidden = true
        updateNavigation()
        slowmodeNote.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        slowmodeNote.textColor = .secondaryLabel
        slowmodeNote.textAlignment = .center
        slowmodeNote.isHidden = true
        let stack = UIStackView(arrangedSubviews: [table, feedback, localEmojiNote, slowmodeNote, inputRow])
        stack.axis = .vertical
        stack.spacing = 0.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            spinner.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: table.centerYAnchor)
        ])
        connect()
    }

    private func updateNavigation() {
        title = tr("Комментарии", "Comments") + (total > 0 ? " · " + String(total) : "")
        let placeholder = replyName.map { tr("Ответ пользователю ", "Reply to ") + $0 } ?? tr("Добавить комментарий…", "Add a comment…")
        composer.placeholder = placeholder
        view.setNeedsLayout()
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let window = view.window, let screen = window.windowScene?.screen,
              let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        let local = window.convert(frame, from: screen.coordinateSpace)
        let height = window.bounds.intersection(local).height
        guard height > 100, local.maxY >= window.bounds.maxY - 1 else { return }
        if !composer.usingStickers { composer.rememberKeyboardHeight(height) }
        guard let sheet = navigationController?.sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
        sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
    }

    @objc private func closeSheet() {
        composer.cancelVoice()
        composer.dismissInput()
        dismiss(animated: true)
    }

    var sheetPosition: ((CGFloat?) -> Void)?
    private final class SheetTracker: NSObject {
        weak var owner: PawlyGramClipComments?
        @objc func tick(_ link: CADisplayLink) {
            guard let owner else { link.invalidate(); return }
            owner.updateSheetPosition()
        }
    }

    private var tracker: CADisplayLink?
    private var lastTop: CGFloat?
    private var lastWindowSize: CGSize = .zero
    private var lastInsets: UIEdgeInsets = .zero

    private func updateSheetPosition(force: Bool = false) {
        guard let sheetPosition, let navigation = navigationController,
              let panel = navigation.viewIfLoaded, let window = panel.window else { return }
        // The thing that moves on iOS 26+ is often an ancestor of the navigation
        // view. Convert between presentation layers all the way to the window.
        let y: CGFloat
        if let layer = panel.layer.presentation(), let root = window.layer.presentation() {
            y = layer.convert(layer.bounds, to: root).minY
        } else {
            y = panel.convert(panel.bounds, to: window).minY
        }
        let insets = window.safeAreaInsets
        let large = navigation.sheetPresentationController?.selectedDetentIdentifier == .large
        let fraction: CGFloat
        if #available(iOS 16.0, *) { fraction = Self.compactFraction } else { fraction = 0.5 }
        let top = PGVideoLayout.sheetTop(measured: y, panelHeight: panel.bounds.height,
            windowHeight: window.bounds.height, safeTop: insets.top, safeBottom: insets.bottom,
            fraction: fraction, expanded: large || panel.traitCollection.verticalSizeClass == .compact)
        guard force || top != lastTop || window.bounds.size != lastWindowSize || insets != lastInsets else { return }
        lastTop = top
        lastWindowSize = window.bounds.size
        lastInsets = insets
        sheetPosition(top)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.presentationController?.presentedView?.overrideUserInterfaceStyle = .dark
        if sheetPosition != nil && tracker == nil {
            let target = SheetTracker()
            target.owner = self
            let link = CADisplayLink(target: target, selector: #selector(SheetTracker.tick(_:)))
            link.preferredFramesPerSecond = 30
            link.add(to: .main, forMode: .common)
            tracker = link
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        liveActive = false
        liveTick?.cancel()
        liveRequest.set(nil)
        liveBusy = false
        liveArrivals.set(nil)
        liveRemovals.set(nil)
        tracker?.invalidate()
        tracker = nil
        sheetPosition?(nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateSheetPosition(force: true)
        startLive()
        composer.prepareKeyboard()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = inputRow.bounds.width
        if lastLayoutWidth == 0.0 {
            lastLayoutWidth = width
        } else if abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            textCache.removeAll()
            DispatchQueue.main.async { [weak self] in
                self?.table.reloadData()
            }
        }
        if width > 0 {
            if let voiceDraft {
                if composerHeight?.constant != 58 { composerHeight?.constant = 58 }
                voiceDraft.frame = CGRect(x: 4, y: 4, width: width - 8, height: 50)
                return
            }
            let height = composer.measure(width: width, maximum: min(212, max(80, view.bounds.height * 0.24))) + 8
            if let constraint = composerHeight, abs(constraint.constant - height) > 0.5 {
                constraint.constant = height
            }
            composer.frame = CGRect(x: 0, y: 4, width: width, height: height - 8)
        }
    }

    private func show(_ message: String?) {
        feedback.setTitle(message, for: .normal)
        feedback.isHidden = message == nil
    }

    private func connect() {
        slowmodeData.set(nil)
        slowmodeRefresh.set(nil)
        slowmodeTick?.cancel()
        slowmodeInterval = 0
        slowmodeUntil = 0
        root = nil
        mayDeleteInDiscussion = false
        retryThread = false
        show(nil)
        updateSend()
        spinner.startAnimating()
        let initial = Promise<([EngineMessage], Int32)?>()
        initialBatch = initial
        initial.set(context.engine.messages.channelPostComments(postId: postId, before: 0))
        resolve.set((context.engine.messages.fetchChannelReplyThreadMessage(messageId: postId, atMessageId: nil)
        |> deliverOnMainQueue).start(next: { [weak self] thread in
            guard let self else { return }
            guard thread.isChannelPost, thread.channelMessageId == self.postId,
                  let id = thread.effectiveMessageId, id.peerId != self.postId.peerId, id.id > 0 else {
                self.unavailable()
                return
            }
            self.root = id
            self.observeSlowmode(in: id.peerId)
            if let target = self.replyTarget, target.peerId != id.peerId { self.cancelReply() }
            self.updateSend()
            self.load(before: 0)
        }, error: { [weak self] _ in self?.unavailable() }))
    }

    private func unavailable() {
        spinner.stopAnimating()
        refresh.endRefreshing()
        retryThread = true
        show(tr("Обсуждение недоступно. Повторить", "Discussion unavailable. Retry"))
    }

    @objc private func retry() {
        guard !posting else { return }
        if retryThread {
            connect()
        } else if retryPage {
            reload()
        } else if !loading, more, displayRows.isEmpty, let last = comments.last {
            load(before: last.id.id)
        }
    }

    @objc private func supportersChanged() {
        guard !table.hasUncommittedUpdates else { return }
        table.reloadData()
    }

    @objc private func reload() {
        guard !posting else {
            refresh.endRefreshing()
            return
        }
        if root == nil {
            connect()
        } else {
            load(before: 0)
        }
    }

    private let liveRequest = MetaDisposable()
    private let liveArrivals = MetaDisposable()
    private let liveRemovals = MetaDisposable()
    private var liveTick: DispatchWorkItem?
    private var liveActive = false
    private var liveBusy = false
    private var liveAgain = false
    private var liveMisses = 0
    private var liveRound = 0
    private var removedRemotely = Set<EngineMessage.Id>()

    private func startLive() {
        guard !liveActive else { return }
        liveActive = true
        liveArrivals.set((context.account.stateManager.notificationMessages |> deliverOnMainQueue).start(next: { [weak self] groups in
            guard let self, let peer = self.root?.peerId,
                  groups.contains(where: { $0.0.contains(where: { $0.id.peerId == peer }) }) else { return }
            self.scheduleLive(0.18)
        }))
        liveRemovals.set((context.account.stateManager.deletedMessages |> deliverOnMainQueue).start(next: { [weak self] updates in
            guard let self, let peer = self.root?.peerId else { return }
            for update in updates {
                guard case let .messageId(id) = update, id.peerId == peer, id != self.root,
                      !self.deleted.contains(id), self.comments.contains(where: { $0.id == id }) else { continue }
                self.removedRemotely.insert(id)
            }
            if !self.removedRemotely.isEmpty {
                self.liveRequest.set(nil)
                self.liveBusy = false
                self.scheduleLive(0.01)
            }
        }))
        scheduleLive(1.0)
    }

    private func scheduleLive(_ delay: Double) {
        guard liveActive else { return }
        if liveBusy { liveAgain = true; return }
        liveTick?.cancel()
        let tick = DispatchWorkItem { [weak self] in self?.fetchLive() }
        liveTick = tick
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: tick)
    }

    private var canMergeLive: Bool {
        liveActive && !loading && !posting && pendingText == nil && !menuVisible &&
            !table.hasUncommittedUpdates && !table.isTracking && !table.isDecelerating &&
            view.window != nil && UIApplication.shared.applicationState == .active
    }

    private func fetchLive() {
        guard canMergeLive, let root else { scheduleLive(0.6); return }
        if !removedRemotely.isEmpty {
            let removed = removedRemotely
            removedRemotely.removeAll()
            let next = comments.filter { !removed.contains($0.id) }
            mergeLive(next, count: max(0, total - (comments.count - next.count)))
            scheduleLive(0.35)
            return
        }
        // Public discussion threads may not be joined or generate any push updates.
        // Reconcile the head and occasionally the older window on screen.
        liveRound += 1
        var before: Int32 = 0
        if liveRound % 4 == 0, comments.count > 40 {
            let visible = (table.indexPathsForVisibleRows ?? []).compactMap { path -> Int32? in
                guard displayRows.indices.contains(path.row), case let .comment(m, _) = displayRows[path.row] else { return nil }
                return m.id.id
            }
            if let id = visible.min(), id < comments[39].id.id { before = id &+ 1 }
        }
        liveBusy = true
        let query = context.engine.messages.channelPostComments(postId: postId, before: before)
        liveRequest.set((query |> take(1) |> deliverOnMainQueue
            |> timeout(9, queue: .mainQueue(), alternate: .single(nil))).start(next: { [weak self] result in
            guard let self else { return }
            self.liveBusy = false
            defer {
                let delay = self.liveAgain ? 0.18 : [3.0, 6, 12, 24, 45][self.liveMisses]
                self.liveAgain = false
                self.scheduleLive(delay)
            }
            guard self.canMergeLive, self.root == root else { return }
            guard let (messages, count) = result else { self.liveMisses = min(4, self.liveMisses + 1); return }
            self.liveMisses = 0
            let batch = messages.filter { $0.id.peerId == root.peerId && $0.id != root }
            guard !batch.isEmpty || count == 0 || before != 0 else { return }
            if before != 0 && batch.isEmpty && count != 0 { return }
            let floor = batch.map { $0.id.id }.min() ?? 0
            let complete = count == 0 || (before == 0 && batch.count >= Int(count))
            var next = self.comments.filter { message in
                if before != 0 && message.id.id >= before { return true }
                return !complete && message.id.id < floor
            }
            let known = Set(self.comments.map { $0.id })
            var unique = Set(next.map { $0.id })
            for message in batch where !self.deleted.contains(message.id) && !self.removedRemotely.contains(message.id) {
                guard before == 0 || known.contains(message.id), unique.insert(message.id).inserted else { continue }
                next.append(message)
            }
            next.sort { $0.id.id > $1.id.id }
            self.mergeLive(next, count: Int(count))
        }))
    }

    private func rowKeys() -> [String] {
        displayRows.map { row in
            switch row {
            case let .comment(item, depth): return "c\(item.id.id):\(depth)"
            case let .pending(depth): return "p\(depth)"
            case let .moreReplies(id): return "r\(id.id):\(threadCounts[id] ?? 0)"
            }
        }
    }

    private func mergeLive(_ next: [EngineMessage], count: Int) {
        if total != count {
            total = count
            updateNavigation()
            updatedCount?(count)
        }
        let oldIds = Set(comments.map { $0.id })
        let removed = oldIds.subtracting(next.map { $0.id })
        var edited = Set<EngineMessage.Id>()
        let oldText = Dictionary(uniqueKeysWithValues: comments.map { ($0.id, $0.text) })
        for item in next {
            if let old = oldText[item.id], old != item.text { edited.insert(item.id) }
            guard !hearts.busy(item.id) else { continue }
            let heart = ClipHeart(item)
            reactions[item.id] = heart
            if popularFirst && !oldIds.contains(item.id) { ranking[item.id] = heart.count }
        }
        for path in table.indexPathsForVisibleRows ?? [] where displayRows.indices.contains(path.row) {
            if case let .comment(item, _) = displayRows[path.row], let heart = reactions[item.id], !moderationNotice(item) {
                (table.cellForRow(at: path) as? ClipCommentCell)?.showHeart(heart)
            }
        }
        if removed.isEmpty && next.count == comments.count && edited.isEmpty {
            if next.count >= count { more = false }
            comments = next
            return
        }
        let old = rowKeys()
        let anchor = table.indexPathsForVisibleRows?.sorted().first.flatMap { path -> (String, CGFloat)? in
            guard table.contentOffset.y > 4, old.indices.contains(path.row) else { return nil }
            return (old[path.row], table.rectForRow(at: path).minY - table.contentOffset.y)
        }
        for id in removed {
            if !deleted.contains(id) { dissolve(id) }
            if replyTarget == id { cancelReply() }
            reactions[id] = nil
            ranking[id] = nil
            expandedParents.remove(id)
        }
        if !edited.isEmpty || !removed.isEmpty { textCache.removeAll() }
        comments = next
        more = next.count < count
        rebuildRows()
        let updated = rowKeys()
        var removals = [IndexPath]()
        var insertions = [IndexPath]()
        for change in updated.difference(from: old) {
            switch change {
            case let .remove(i, _, _): removals.append(IndexPath(row: i, section: 0))
            case let .insert(i, _, _): insertions.append(IndexPath(row: i, section: 0))
            }
        }
        if !edited.isEmpty || removals.count + insertions.count > 60 || table.numberOfRows(inSection: 0) != old.count {
            table.reloadData()
        } else if !removals.isEmpty || !insertions.isEmpty {
            table.performBatchUpdates({
                self.table.deleteRows(at: removals, with: .none)
                self.table.insertRows(at: insertions, with: UIAccessibility.isReduceMotionEnabled ? .none : .fade)
            })
        }
        if let (key, offset) = anchor, let index = updated.firstIndex(of: key) {
            table.layoutIfNeeded()
            let target = table.rectForRow(at: IndexPath(row: index, section: 0)).minY - offset
            table.contentOffset.y = min(max(0, target), max(0, table.contentSize.height + table.contentInset.bottom - table.bounds.height))
        }
        resolveEmoji(next.filter { !filteredOut($0) })
    }

    private func load(before: Int32) {
        guard let root else { return }
        if liveBusy {
            liveRequest.set(nil)
            liveBusy = false
            scheduleLive(2)
        }
        if before == 0 { automaticPagesLeft = popularFirst ? 2 : 0 }
        loading = true
        retryPage = false
        show(nil)
        if comments.isEmpty && pendingText == nil {
            spinner.startAnimating()
        }
        let batchRequest = initialBatch
        let pageSignal = batchRequest?.get() ?? context.engine.messages.channelPostComments(postId: postId, before: before)
        initialBatch = nil
        history.set((pageSignal
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self, batchRequest] page in
            _ = batchRequest
            guard let self else { return }
            self.spinner.stopAnimating()
            self.refresh.endRefreshing()
            self.loading = false
            guard let (messages, count) = page else {
                self.retryPage = true
                self.show(self.tr("Не удалось загрузить. Повторить", "Could not load comments. Retry"))
                return
            }
            let batch = messages.filter { $0.id.peerId == root.peerId && $0.id != root && !self.deleted.contains($0.id) }
            let firstPage = before == 0
            if firstPage {
                var retained = Set(self.comments.map { $0.id })
                retained.subtract(batch.map { $0.id })
                self.reactions = self.reactions.filter { retained.contains($0.key) || self.hearts.busy($0.key) }
            }
            for message in batch where !self.hearts.busy(message.id) {
                self.reactions[message.id] = ClipHeart(message)
            }
            if firstPage {
                self.textCache.removeAll()
                if let (text, entities, newest) = self.localDecoration {
                    let matches = batch.filter { $0.author?.id == self.context.account.peerId && $0.id.id > newest && $0.text == text }
                    if matches.count == 1, let match = matches.first {
                        if Self.decorations.count >= 200, let old = Self.decorations.keys.first { Self.decorations[old] = nil }
                        Self.decorations[self.draftKey + "." + String(match.id.id)] = (text, entities)
                    }
                    self.localDecoration = nil
                }
            }
            let previous: [EngineMessage]
            if firstPage, let oldest = batch.map({ $0.id.id }).min(), count > Int32(batch.count) {
                previous = self.comments.filter { $0.id.id < oldest }
            } else {
                previous = firstPage ? [] : self.comments
            }
            var knownIds = Set(previous.map { $0.id })
            var combined = previous
            var addedAny = false
            for message in batch where !knownIds.contains(message.id) {
                knownIds.insert(message.id)
                combined.append(message)
                addedAny = true
            }
            combined.sort { $0.id.id > $1.id.id }
            let anchor = self.table.indexPathsForVisibleRows?.sorted().first.flatMap { path -> (EngineMessage.Id, CGFloat)? in
                guard !firstPage, self.popularFirst, self.table.contentOffset.y > 4, self.displayRows.indices.contains(path.row),
                      case let .comment(message, _) = self.displayRows[path.row] else { return nil }
                return (message.id, self.table.rectForRow(at: path).minY - self.table.contentOffset.y)
            }
            self.comments = combined
            // Freeze the order between page loads: reacting should never move a row under the finger.
            if self.popularFirst {
                self.ranking.removeAll(keepingCapacity: true)
                for message in combined {
                    self.ranking[message.id] = (self.reactions[message.id] ?? ClipHeart(message)).count
                }
            }
            self.resolveEmoji(combined.filter { !self.filteredOut($0) })
            self.more = addedAny && self.comments.count < Int(count)
            self.total = Int(count)
            self.updateNavigation()
            self.updatedCount?(self.total)
            if firstPage && !self.posting {
                self.pendingText = nil
                self.pendingMedia = nil
                self.pendingTarget = nil
                self.pendingEntities = []
            }
            self.rebuildRows()
            self.table.reloadData()
            if let (id, offset) = anchor, let index = self.displayRows.firstIndex(where: { row in
                if case let .comment(message, _) = row { return message.id == id }
                return false
            }) {
                self.table.layoutIfNeeded()
                let y = self.table.rectForRow(at: IndexPath(row: index, section: 0)).minY - offset
                self.table.contentOffset.y = min(max(0, y), max(0, self.table.contentSize.height + self.table.contentInset.bottom - self.table.bounds.height))
            }
            // Telegram pages replies by date. Sample up to three pages for the first
            // ranking, then load on demand. Never move a row during a gesture.
            if (self.automaticPagesLeft > 0 || self.displayRows.isEmpty), self.more, !self.loading,
               (self.comments.count < 120 || self.displayRows.isEmpty && self.comments.count < 300),
               !self.posting, !self.recording, self.playing == nil,
               !self.table.isDragging, !self.table.isDecelerating, self.table.contentOffset.y <= 4,
               let last = self.comments.last, last.id.id != before {
                self.automaticPagesLeft = max(0, self.automaticPagesLeft - 1)
                self.load(before: last.id.id)
            } else {
                self.automaticPagesLeft = 0
                if self.more && self.displayRows.isEmpty {
                    self.show(self.tr("Показать ещё", "Show more"))
                }
            }
        }))
    }

    private static let groupHelp = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(162726413))
    private func moderationNotice(_ message: EngineMessage) -> Bool {
        message.author?.id == Self.groupHelp && message.forwardInfo == nil
    }
    private func filteredOut(_ message: EngineMessage) -> Bool {
        // Match Telegram's authenticated sender and the subject of the warning.
        // Never infer its recipient from a bare username or a number in the reason.
        if message.author?.id == Self.groupHelp {
            guard moderationNotice(message) else { return true }
            return !PGModerationTarget.matches(message.text, account: context.account.peerId.id._internalGetInt64Value())
        }
        if let author = message.author, filters.ignoredCommenters[String(author.id.toInt64())] != nil { return true }
        if !filters.showVoiceComments || !filters.showStickerComments {
            for case let file as TelegramMediaFile in message.media {
                if file.isVoice && !filters.showVoiceComments { return true }
                if !filters.showStickerComments && (file.isSticker || file.isAnimatedSticker || file.isVideoSticker) { return true }
            }
        }
        return false
    }

    private func rebuildRows() {
        let rootId = self.root
        var byId: [EngineMessage.Id: EngineMessage] = [:]
        for message in comments where !deleted.contains(message.id) && !filteredOut(message) {
            byId[message.id] = message
        }
        func directParentId(of message: EngineMessage) -> EngineMessage.Id? {
            guard let reply = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first else { return nil }
            if reply.messageId != message.id, byId[reply.messageId] != nil {
                if let rootId = rootId, reply.messageId == rootId {
                    // Direct reply to the discussion root.
                } else {
                    return reply.messageId
                }
            }
            if let threadId = reply.threadMessageId, threadId != message.id, byId[threadId] != nil {
                if let rootId = rootId, threadId == rootId {
                    return nil
                }
                return threadId
            }
            return nil
        }
        func topLevelParentId(of message: EngineMessage) -> EngineMessage.Id? {
            var currentId = directParentId(of: message)
            var visited = Set<EngineMessage.Id>([message.id])
            var resolved: EngineMessage.Id?
            while let id = currentId, let parent = byId[id], visited.insert(id).inserted {
                resolved = id
                currentId = directParentId(of: parent)
            }
            return resolved
        }
        var topLevel: [EngineMessage] = []
        var children: [EngineMessage.Id: [EngineMessage]] = [:]
        for message in byId.values {
            if let parentId = topLevelParentId(of: message) {
                children[parentId, default: []].append(message)
            } else {
                topLevel.append(message)
            }
        }
        topLevel.sort { lhs, rhs in
            let a = ranking[lhs.id] ?? 0
            let b = ranking[rhs.id] ?? 0
            return a == b ? lhs.id.id > rhs.id.id : a > b
        }
        threadCounts.removeAll()
        var rows: [ClipCommentRow] = []
        let pendingParent = pendingTarget.flatMap { byId[$0] }.map { topLevelParentId(of: $0) ?? $0.id }
        if pendingText != nil && pendingParent == nil { rows.append(.pending(0)) }
        for parent in topLevel {
            rows.append(.comment(parent, 0))
            let replies = (children[parent.id] ?? []).sorted { $0.id.id < $1.id.id }
            let expanded = expandedParents.contains(parent.id)
            for reply in replies.prefix(expanded ? replies.count : 1) {
                rows.append(.comment(reply, 1))
            }
            if pendingText != nil && pendingParent == parent.id {
                rows.append(.pending(1))
            }
            if replies.count > 1 {
                threadCounts[parent.id] = replies.count - 1
                rows.append(.moreReplies(parent.id))
            }
        }
        displayRows = rows
        if rows.isEmpty {
            emptyLabel.text = comments.contains(where: filteredOut)
                ? tr("Комментарии скрыты фильтрами", "Comments hidden by filters")
                : tr("Оставьте первый комментарий", "Be the first to comment")
        }
        table.backgroundView = rows.isEmpty && !loading && !retryThread && !retryPage ? emptyLabel : nil
    }

    private func showPendingRow() {
        guard let index = displayRows.firstIndex(where: { row in
            if case .pending = row { return true }
            return false
        }) else { return }
        table.scrollToRow(at: IndexPath(row: index, section: 0), at: index == 0 ? .top : .none, animated: false)
    }

    private func expandTarget() {
        guard var id = replyTarget else { return }
        var seen = Set<EngineMessage.Id>()
        while seen.insert(id).inserted {
            expandedParents.insert(id)
            guard let message = comments.first(where: { $0.id == id }),
                  let item = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first,
                  item.messageId != root else { break }
            id = item.messageId
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        table.indexPathForRow(at: touch.location(in: table)) == nil
    }

    @objc private func clearBackgroundReply(_ tap: UITapGestureRecognizer) {
        guard !recording, !posting, table.indexPathForRow(at: tap.location(in: table)) == nil else { return }
        composer.dismissInput()
        if replyTarget != nil { cancelReply() }
    }

    private func cancelReply() {
        replyTarget = nil
        replyName = nil
        updateNavigation()
    }

    private func beginReply(_ message: EngineMessage, name: String) {
        guard voiceDraft == nil, !recording, !posting, message.id.peerId == root?.peerId, comments.contains(where: { $0.id == message.id }) else { return }
        replyTarget = message.id
        replyName = name.isEmpty ? tr("Пользователь", "User") : name
        updateNavigation()
        view.layoutIfNeeded()
        composer.activateInput()
    }

    private func like(_ message: EngineMessage, cell: ClipCommentCell) {
        let id = message.id
        guard id.peerId == root?.peerId, comments.contains(where: { $0.id == id }) else { return }
        var state = reactions[id] ?? ClipHeart(message)
        state.select(!state.liked)
        reactions[id] = state
        cell.showHeart(state)
        if state.liked && !UIAccessibility.isReduceMotionEnabled { cell.animateHeart() }
        hearts.set(state.liked, id: id, peer: message.enginePeers[id.peerId]) { [weak self] result, status in
            guard let self, !self.deleted.contains(id) else { return }
            let actual = result ?? ClipHeart(message)
            self.reactions[id] = actual
            for index in self.table.indexPathsForVisibleRows ?? [] where self.displayRows.indices.contains(index.row) {
                if case let .comment(visible, _) = self.displayRows[index.row], visible.id == id {
                    (self.table.cellForRow(at: index) as? ClipCommentCell)?.showHeart(actual)
                }
            }
            self.log?("Реакция · комментарий · \(status.rawValue)")
            switch status {
            case .applied: break
            case .restricted: self.show(self.tr("Реакция недоступна в обсуждении", "Reaction not allowed in this discussion"))
            case .limited: self.show(self.tr("Достигнут лимит реакций", "Reaction limit reached"))
            case .uncertain: self.show(self.tr("Нет ответа. Обновите комментарии", "No response. Refresh comments"))
            case .unavailable, .failed: self.show(self.tr("Не удалось изменить реакцию на комментарий", "Couldn’t update the comment reaction"))
            }
        }
    }

    private func observeSlowmode(in peerId: EnginePeer.Id) {
        var requested = false
        slowmodeData.set((context.engine.data.subscribe(
            TelegramEngine.EngineData.Item.Peer.Peer(id: peerId),
            TelegramEngine.EngineData.Item.Peer.SlowmodeTimeout(id: peerId),
            TelegramEngine.EngineData.Item.Peer.SlowmodeValidUntilTimeout(id: peerId),
            TelegramEngine.EngineData.Item.Peer.BoostsToUnrestrict(id: peerId),
            TelegramEngine.EngineData.Item.Peer.AppliedBoosts(id: peerId)
        ) |> deliverOnMainQueue).start(next: { [weak self] peer, interval, until, required, boosts in
            guard let self, self.root?.peerId == peerId else { return }
            if case let .channel(channel)? = peer {
                self.mayDeleteInDiscussion = channel.hasPermission(.deleteAllMessages)
            } else {
                self.mayDeleteInDiscussion = false
            }
            let exempt = required.map { (boosts ?? -1) >= $0 } ?? false
            if case let .channel(channel)? = peer, channel.isRestrictedBySlowmode, !exempt {
                self.slowmodeInterval = max(0, interval ?? 0)
                self.slowmodeUntil = max(0, until ?? 0)
                if !requested {
                    requested = true
                    self.refreshSlowmode(peerId)
                }
            } else {
                self.slowmodeInterval = 0
                self.slowmodeUntil = 0
            }
            self.updateSend()
        }))
    }

    private func refreshSlowmode(_ peerId: EnginePeer.Id) {
        slowmodeRefresh.set(context.engine.peers.fetchAndUpdateCachedPeerData(peerId: peerId).start())
    }

    private func applyWait(_ error: StandaloneSendMessagesError) -> Bool {
        guard case .slowmodeActive? = error.reason else { return false }
        if let wait = error.slowmodeWait {
            slowmodeUntil = Int32(clamping: Int64(Date().timeIntervalSince1970) + Int64(wait))
        } else {
            refreshSlowmode(error.peerId)
            show(tr("В обсуждении включён медленный режим", "Slow mode is enabled in this discussion"))
        }
        updateSend()
        return true
    }

    private func updateSend() {
        let wait = remainingWait
        let slowmode = wait > 0 ? ChatSlowmodeState(timeout: max(wait, slowmodeInterval), variant: .timestamp(slowmodeUntil)) : nil
        composer.configure(enabled: root != nil && !posting, slowmode: slowmode)
        voiceSend?.isEnabled = wait == 0 && !posting
        // The chat panel owns the native empty-field timer. Only use a second
        // label when a draft obscures that placeholder.
        slowmodeNote.isHidden = wait == 0 || (voiceDraft == nil && composer.inputTextState.isEmpty)
        slowmodeTick?.cancel()
        slowmodeTick = nil
        if wait > 0 {
            if !slowmodeNote.isHidden {
                slowmodeNote.text = tr("Медленный режим · ", "Slow mode · ") + String(format: "%d:%02d", wait / 60, wait % 60)
            }
            let tick = DispatchWorkItem { [weak self] in self?.updateSend() }
            slowmodeTick = tick
            let now = Date().timeIntervalSince1970
            DispatchQueue.main.asyncAfter(deadline: .now() + (floor(now) + 1.02 - now), execute: tick)
        }
        let state = composer.inputTextState
        var showNote = false
        if !premium && !state.isEmpty {
            let value = state.inputText
            value.enumerateAttribute(ChatTextInputAttributes.customEmoji, in: NSRange(location: 0, length: value.length)) { attribute, _, stop in
                if attribute != nil { showNote = true; stop.pointee = true }
            }
        }
        localEmojiNote.isHidden = !showNote
        view.setNeedsLayout()
    }

    private func submit() {
        guard let root, !posting, remainingWait == 0, let (text, entities) = draft() else { return }
        guard text.utf16.count <= 4096 else {
            show(tr("Комментарий слишком длинный", "Comment is too long"))
            return
        }
        let newest = comments.first?.id.id ?? 0
        let localOnly = !premium && !entities.isEmpty
        pendingState = composer.inputTextState
        persistDraft()
        let key = draftKey
        // A pre-send page could otherwise overwrite the refreshed first page.
        history.set(nil)
        loading = false
        refresh.endRefreshing()
        posting = true
        composer.dismissInput()
        pendingMedia = nil
        pendingTarget = replyTarget
        expandTarget()
        pendingText = text
        pendingEntities = entities
        composer.restore(ChatTextInputState())
        textCache.removeAll()
        rebuildRows()
        updateSend()
        show(nil)
        spinner.stopAnimating()
        table.reloadData()
        showPendingRow()
        let onCount = updatedCount
        let nextTotal = total + 1
        // The network send must survive dismissal of the sheet. No automatic
        // resubmission on refresh, and only the server's .done counts as sent.
        let _ = (context.engine.messages.sendSilentChannelComment(replyTo: root, target: replyTarget, text: text, entities: localOnly ? [] : entities)
        |> deliverOnMainQueue).start(next: { [weak self] event in
            guard case .done = event else { return }
            onCount?(nextTotal)
            Self.drafts[key] = nil
            guard let self else { return }
            if localOnly { self.localDecoration = (text, entities, newest) }
            self.pendingState = nil
            self.didSend(total: nextTotal)
        }, error: { [weak self] error in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.pendingMedia = nil
            self.pendingTarget = nil
            self.pendingEntities = []
            if let state = self.pendingState { self.composer.restore(state) }
            self.pendingState = nil
            self.textCache.removeAll()
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            guard !self.applyWait(error) else { return }
            self.show(self.tr("Не удалось отправить. Текст сохранён", "Could not send. Your draft is here"))
        })
    }

    var sentForRecommendations: (() -> Void)?
    private func didSend(total: Int) {
        sentForRecommendations?()
        self.total = total
        // The postbox observer may deliver the committed deadline a run-loop later.
        if slowmodeInterval > 0 && remainingWait == 0 {
            slowmodeUntil = Int32(clamping: Int64(Date().timeIntervalSince1970) + Int64(slowmodeInterval))
        }
        posting = false
        expandTarget()
        cancelReply()
        // The send has been acknowledged even if refreshing the thread takes longer.
        for path in table.indexPathsForVisibleRows ?? [] where displayRows.indices.contains(path.row) {
            if case .pending = displayRows[path.row], let cell = table.cellForRow(at: path) as? ClipCommentCell {
                cell.ageLabel.text = tr("сейчас", "now")
                cell.setNeedsLayout()
            }
        }
        updateSend()
        load(before: 0)
    }

    private func configurePlayback(_ row: ClipVoiceRow) {
        row.focus = { [weak self, weak row] busy in
            guard let self, let row else { return }
            if busy {
                let previous = self.playing
                self.playing = row
                if previous !== row { previous?.stop() }
                self.audioFocus?(true)
            } else if self.playing === row {
                self.playing = nil
                if !self.recording { self.audioFocus?(false) }
            }
        }
    }

    private func previewRecording(_ file: TelegramMediaFile) {
        guard view.window != nil, voiceDraft == nil, !posting else { return }
        composer.dismissInput()
        let row = ClipVoiceRow(context: context, file: file)
        configurePlayback(row)
        let discard = UIButton(type: .system)
        discard.tintColor = .systemRed
        discard.accessibilityLabel = tr("Удалить запись", "Discard recording")
        discard.setImage(UIImage(systemName: "trash"), for: .normal)
        let send = UIButton(type: .system)
        send.tintColor = .systemBlue
        send.accessibilityLabel = tr("Отправить", "Send")
        send.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 32)), for: .normal)
        for button in [discard, send] {
            button.widthAnchor.constraint(equalToConstant: 46).isActive = true
            let submit = button === send
            button.addAction(UIAction { [weak self, weak row] _ in
                guard let self, self.voiceDraft != nil, !submit || self.remainingWait == 0 else { return }
                row?.stop()
                self.voiceDraft?.removeFromSuperview()
                self.voiceDraft = nil
                self.composer.isHidden = false
                self.updateSend()
                if submit { self.sendMedia(file, voice: true) }
            }, for: .touchUpInside)
        }
        let stack = UIStackView(arrangedSubviews: [discard, row, send])
        stack.axis = .horizontal
        voiceDraft = stack
        voiceSend = send
        composer.isHidden = true
        inputRow.addSubview(stack)
        updateSend()
    }

    private func sendMedia(_ file: TelegramMediaFile, voice: Bool) {
        guard let root = root, !posting else { return }
        guard remainingWait == 0 else {
            if voice { previewRecording(file) }
            return
        }
        history.set(nil)
        loading = false
        refresh.endRefreshing()
        posting = true
        composer.dismissInput()
        pendingMedia = file
        pendingTarget = replyTarget
        expandTarget()
        pendingText = voice ? tr("Голосовое сообщение", "Voice message") : tr("Стикер", "Sticker")
        pendingEntities = []
        textCache.removeAll()
        rebuildRows()
        updateSend()
        show(nil)
        spinner.stopAnimating()
        table.reloadData()
        showPendingRow()
        let onCount = updatedCount
        let nextTotal = total + 1
        let _ = (context.engine.messages.sendSilentChannelComment(replyTo: root, target: replyTarget, media: AnyMediaReference.standalone(media: file))
        |> deliverOnMainQueue).start(next: { [weak self] event in
            guard case .done = event else { return }
            onCount?(nextTotal)
            guard let self else { return }
            self.didSend(total: nextTotal)
        }, error: { [weak self] error in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.pendingMedia = nil
            self.pendingTarget = nil
            self.pendingEntities = []
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            if voice { self.previewRecording(file) }
            guard !self.applyWait(error) else { return }
            if voice {
                self.show(self.tr("Не удалось отправить. Запись можно отправить ещё раз", "Could not send. You can retry the recording."))
            } else {
                self.show(self.tr("Не удалось отправить стикер", "Could not send sticker"))
            }
        })
    }

    // MARK: - Comment body

    private func stickerFile(in message: EngineMessage) -> TelegramMediaFile? {
        for media in message.media {
            guard let file = media as? TelegramMediaFile else { continue }
            if file.isVoice || file.isSticker || file.isAnimatedSticker || file.isVideoSticker {
                return file
            }
            for attribute in file.attributes {
                if case .CustomEmoji = attribute {
                    return file
                }
            }
        }
        return nil
    }

    private func body(for message: EngineMessage) -> ClipCommentBody {
        if !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let entities = message.attributes.compactMap { $0 as? TextEntitiesMessageAttribute }.first?.entities ?? []
            if message.author?.id == context.account.peerId,
               let local = Self.decorations[draftKey + "." + String(message.id.id)], local.0 == message.text {
                return .text(message.text, local.1)
            }
            return .text(message.text, entities)
        }
        if let file = stickerFile(in: message) {
            return .sticker(file)
        }
        return .text(tr("Вложение", "Attachment"), [])
    }

    private func textContent(text: String, entities: [MessageTextEntity], message: EngineMessage?, width: CGFloat, cacheKey: String) -> ClipCommentTextContent? {
        guard width > 0.0 else { return nil }
        let key = cacheKey + "#" + String(Int(width.rounded(.up)))
        if let cached = textCache[key] {
            return cached
        }
        // Preserve the Unicode fallback while Telegram is resolving a custom emoji.
        let visibleEntities = entities.filter { entity in
            guard case let .CustomEmoji(_, id) = entity.type else { return true }
            let key = EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: id)
            return emojiFiles[key] != nil || message?.associatedMedia[key] != nil
        }
        let attributed = stringWithAppliedEntities(
            text,
            entities: visibleEntities,
            baseColor: .white,
            linkColor: UIColor(red: 0.42, green: 0.64, blue: 1.0, alpha: 1.0),
            baseFont: ClipCommentStyle.bodyFont,
            linkFont: ClipCommentStyle.bodyFont,
            boldFont: ClipCommentStyle.boldFont,
            italicFont: ClipCommentStyle.italicFont,
            boldItalicFont: ClipCommentStyle.boldItalicFont,
            fixedFont: ClipCommentStyle.fixedFont,
            blockQuoteFont: ClipCommentStyle.italicFont,
            message: message?._asMessage(),
            entityFiles: emojiFiles
        )
        let content = ClipCommentTextContent(arguments: TextNodeLayoutArguments(
            attributedString: attributed,
            backgroundColor: nil,
            maximumNumberOfLines: 0,
            truncationType: .end,
            constrainedSize: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            alignment: .natural
        ))
        textCache[key] = content
        return content
    }

    private func rowHeight(for row: ClipCommentRow, width: CGFloat) -> CGFloat {
        switch row {
        case let .pending(depth):
            let bodyHeight: CGFloat
            if let file = pendingMedia {
                bodyHeight = file.isVoice ? 50 : ClipCommentStyle.stickerSize(depth: depth)
            } else {
                let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: false)
                let content = textContent(text: pendingText ?? "", entities: pendingEntities, message: nil, width: textWidth, cacheKey: "pending")
                bodyHeight = content?.layout.size.height ?? 20
            }
            return ClipCommentStyle.rowHeight(bodyHeight: bodyHeight, depth: depth, actionable: true)
        case let .comment(message, depth):
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: true)
            switch body(for: message) {
            case let .text(text, entities):
                let content = textContent(text: text, entities: entities, message: message, width: textWidth, cacheKey: String(describing: message.id))
                let bodyHeight = content?.layout.size.height ?? 20.0
                return ClipCommentStyle.rowHeight(bodyHeight: bodyHeight, depth: depth, actionable: true)
            case let .sticker(file):
                return ClipCommentStyle.rowHeight(bodyHeight: file.isVoice ? 50 : ClipCommentStyle.stickerSize(depth: depth), depth: depth, actionable: true)
            }
        case .moreReplies:
            return 38.0
        }
    }

    // MARK: - Table view

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return displayRows.count
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard displayRows.indices.contains(indexPath.row) else { return 44.0 }
        let width = tableView.bounds.width > 0.0 ? tableView.bounds.width : view.bounds.width
        return rowHeight(for: displayRows[indexPath.row], width: width)
    }

    private func moreTitle(_ count: Int) -> String {
        if !russian { return count == 1 ? "View 1 more reply" : "View \(count) more replies" }
        let noun: String
        switch (count % 100, count % 10) {
        case (11...14, _): noun = "ответов"
        case (_, 1): noun = "ответ"
        case (_, 2...4): noun = "ответа"
        default: noun = "ответов"
        }
        return "Ещё \(count) \(noun)"
    }

    private func configureMore(_ cell: UITableViewCell, id: EngineMessage.Id) {
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        cell.selectionStyle = .none
        let expanded = expandedParents.contains(id)
        var content = UIListContentConfiguration.cell()
        content.text = expanded ? tr("Скрыть ответы", "Hide replies") : moreTitle(threadCounts[id] ?? 0)
        content.textProperties.font = .systemFont(ofSize: 14, weight: .medium)
        content.textProperties.color = .secondaryLabel
        content.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down")
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        content.imageProperties.tintColor = .secondaryLabel
        content.imageToTextPadding = 7
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: ClipCommentStyle.textX(depth: 0), bottom: 0, trailing: 12)
        cell.contentConfiguration = content
        cell.accessibilityTraits = .button
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard displayRows.indices.contains(indexPath.row) else { return UITableViewCell() }
        let row = displayRows[indexPath.row]
        switch row {
        case let .moreReplies(id):
            let cell = tableView.dequeueReusableCell(withIdentifier: "More", for: indexPath)
            configureMore(cell, id: id)
            return cell
        case let .pending(depth):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Comment", for: indexPath) as? ClipCommentCell ?? ClipCommentCell(style: .default, reuseIdentifier: "Comment")
            let width = tableView.bounds.width > 0.0 ? tableView.bounds.width : view.bounds.width
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: false)
            let content = pendingMedia == nil ? textContent(text: pendingText ?? "", entities: pendingEntities, message: nil, width: textWidth, cacheKey: "pending") : nil
            let name = accountPeer?.compactDisplayTitle ?? tr("Пользователь", "User")
            cell.display(context: context, peer: accountPeer, name: name, depth: depth, russian: russian, textContent: content, stickerFile: pendingMedia, heart: nil, actionable: false)
            cell.ageLabel.text = posting ? tr("Отправка…", "Sending…") : tr("сейчас", "now")
            if let row = cell.voiceRow { configurePlayback(row) }
            return cell
        case let .comment(message, depth):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Comment", for: indexPath) as? ClipCommentCell ?? ClipCommentCell(style: .default, reuseIdentifier: "Comment")
            let peer = message.author
            let seconds = max(0, Int(Date().timeIntervalSince1970) - Int(message.timestamp))
            let age: String
            switch seconds {
            case 0..<60: age = tr("сейчас", "now")
            case 60..<3600: age = String(seconds / 60) + tr(" мин", "m")
            case 3600..<86400: age = String(seconds / 3600) + tr(" ч", "h")
            case 86400..<604800: age = String(seconds / 86400) + tr(" дн", "d")
            default:
                let stamp = DateFormatter()
                stamp.locale = Locale(identifier: russian ? "ru_RU" : "en_US")
                stamp.setLocalizedDateFormatFromTemplate(seconds < 31536000 ? "dMMM" : "dMMMyy")
                age = stamp.string(from: Date(timeIntervalSince1970: Double(message.timestamp)))
            }
            let notice = moderationNotice(message)
            let name = notice ? "PawlyGram" : (peer?.compactDisplayTitle ?? tr("Пользователь", "User"))
            let width = tableView.bounds.width > 0.0 ? tableView.bounds.width : view.bounds.width
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: true)
            var content: ClipCommentTextContent?
            var sticker: TelegramMediaFile?
            switch body(for: message) {
            case let .text(text, entities):
                content = textContent(text: text, entities: entities, message: message, width: textWidth, cacheKey: String(describing: message.id))
            case let .sticker(file):
                sticker = file
            }
            let heart = reactions[message.id] ?? ClipHeart(message)
            cell.display(context: context, peer: peer, name: name, depth: depth, russian: russian, textContent: content, stickerFile: sticker, heart: heart, actionable: !notice, moderation: notice)
            if notice {
                cell.ageLabel.text = "Group Help · " + age
                cell.onProfile = { [weak self] in
                    guard let self, let open = self.openModerationBot else { return }
                    self.dismiss(animated: true) { open() }
                }
                return cell
            }
            if let peer { showRelationship(peer, in: cell) }
            cell.ageLabel.text = age
            if let sticker, !sticker.isVoice {
                cell.onSticker = { [weak self] in self?.openPack(sticker) }
            }
            if let row = cell.voiceRow {
                configurePlayback(row)
            }
            cell.onProfile = { [weak self] in
                guard let self, let peer = peer, let open = self.openProfile else { return }
                self.dismiss(animated: true) { open(peer) }
            }
            cell.onReply = { [weak self] in
                self?.beginReply(message, name: name)
            }
            cell.onLike = { [weak self, weak cell] in
                if let cell = cell {
                    self?.like(message, cell: cell)
                }
            }
            return cell
        }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !tableView.hasUncommittedUpdates, displayRows.indices.contains(indexPath.row) else { return }
        guard case let .moreReplies(parentId) = displayRows[indexPath.row] else {
            if !recording && !posting {
                composer.dismissInput()
                if replyTarget != nil { cancelReply() }
            }
            return
        }
        let cell = tableView.cellForRow(at: indexPath)
        let previouslyExpanded = expandedParents.contains(parentId)
        if previouslyExpanded { expandedParents.remove(parentId) } else { expandedParents.insert(parentId) }
        let oldCount = displayRows.count
        rebuildRows()
        let delta = abs(displayRows.count - oldCount)
        // A pending reply sits between the children and the disclosure row.
        let pendingOffset: Int
        let newIndex = indexPath.row + (previouslyExpanded ? -delta : delta)
        if newIndex > 0, displayRows.indices.contains(newIndex - 1), case .pending = displayRows[newIndex - 1] {
            pendingOffset = 1
        } else {
            pendingOffset = 0
        }
        let first = indexPath.row - (previouslyExpanded ? delta : 0) - pendingOffset
        let paths = (first ..< first + delta).map { IndexPath(row: $0, section: 0) }
        if let cell { configureMore(cell, id: parentId) }
        tableView.performBatchUpdates({
            if previouslyExpanded { tableView.deleteRows(at: paths, with: .fade) }
            else { tableView.insertRows(at: paths, with: .fade) }
        })
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        (cell as? ClipCommentCell)?.stopStories()
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if let comment = cell as? ClipCommentCell, let peer = comment.sponsorPeer,
           peer.namespace == Namespaces.Peer.CloudUser {
            storySources = storySources.filter { $0.value.list != nil }
            let source = storySources[peer]?.list ?? PeerExpiringStoryListContext(account: context.account, peerId: peer)
            storySources[peer] = StorySource(source)
            comment.observeStories(source, peer: peer) { [weak self] in
                guard let self, let open = self.openStories, self.presentedViewController == nil,
                      PawlyGramSupporters.contains(peer.id._internalGetInt64Value()) else { return }
                self.composer.cancelVoice()
                self.composer.dismissInput()
                self.dismiss(animated: true) { open(peer) }
            }
        }
        guard more, !loading, !posting, !retryPage, !tableView.hasUncommittedUpdates else { return }
        if indexPath.row >= displayRows.count - 5, let last = comments.last {
            load(before: last.id.id)
        }
    }

    // UIKit lifts the cell out of the table while its context menu is
    // visible. Wait until it has returned before taking the dust snapshot.
    func tableView(_ tableView: UITableView, willDisplayContextMenu configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        menuVisible = true
    }

    func tableView(_ tableView: UITableView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionAnimating?) {
        let finish: () -> Void = { [weak self] in
            guard let self else { return }
            self.menuVisible = false
            let action = self.pendingMenuAction
            self.pendingMenuAction = nil
            action?()
        }
        if let animator { animator.addCompletion { DispatchQueue.main.async(execute: finish) } }
        else { DispatchQueue.main.async(execute: finish) }
    }

    private func afterMenu(_ action: @escaping () -> Void) {
        if menuVisible { pendingMenuAction = action }
        else { action() }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard displayRows.indices.contains(indexPath.row), case let .comment(message, _) = displayRows[indexPath.row] else { return nil }
        guard !moderationNotice(message) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = [
                UIAction(title: self.tr("Ответить", "Reply"), image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] _ in
                    self?.beginReply(message, name: message.author?.compactDisplayTitle ?? "")
                }
            ]
            if !message.text.isEmpty {
                actions.append(UIAction(title: self.tr("Скопировать", "Copy"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = message.text
                })
            }
            if let peer = message.author {
                actions.append(UIAction(title: self.tr("Профиль", "Profile"), image: UIImage(systemName: "person.crop.circle")) { [weak self] _ in
                    guard let self, let open = self.openProfile else { return }
                    self.dismiss(animated: true) { open(peer) }
                })
                if peer.id != self.context.account.peerId {
                    actions.append(UIAction(title: self.tr("Скрыть комментарии автора", "Hide this author"), image: UIImage(systemName: "eye.slash")) { [weak self] _ in
                        self?.afterMenu { [weak self] in self?.hideCommenter(peer) }
                    })
                    actions.append(UIAction(title: self.tr("Пожаловаться", "Report"), image: UIImage(systemName: "flag"), attributes: .destructive) { [weak self] _ in
                        self?.afterMenu { [weak self] in self?.reportComment(message) }
                    })
                }
                if self.canDelete(message) {
                    actions.append(UIAction(title: self.tr("Удалить", "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.afterMenu { [weak self] in self?.removeComment(message) }
                    })
                }
            }
            return UIMenu(children: actions)
        }
    }

    private func canDelete(_ message: EngineMessage) -> Bool {
        guard let root, message.id.peerId == root.peerId, message.id != root,
              message.id.namespace == Namespaces.Message.Cloud, message.id.id > 0 else { return false }
        return message.author?.id == context.account.peerId || mayDeleteInDiscussion
    }

    private func hideCommenter(_ peer: EnginePeer) {
        guard peer.id != context.account.peerId else { return }
        let alert = UIAlertController(title: tr("Скрыть комментарии?", "Hide comments?"),
            message: peer.compactDisplayTitle + "\n" + tr("Вернуть автора можно в настройках клипов в разделе «Комментарии». Это не блокирует личные сообщения.", "Restore this author in Clips Settings → Comments. Private messages are unaffected."), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: tr("Скрыть", "Hide"), style: .default) { [weak self] _ in
            guard let self else { return }
            self.filters = PawlyGramClipsSettings(context: self.context)
            self.filters.ignoredCommenters[String(peer.id.toInt64())] = peer.compactDisplayTitle
            self.filters.save(context: self.context)
            if let target = self.replyTarget, self.comments.contains(where: { $0.id == target && $0.author?.id == peer.id }) {
                self.cancelReply()
            }
            self.playing?.stop()
            self.rebuildRows()
            self.table.reloadData()
            if self.displayRows.isEmpty && self.more && !self.loading, let last = self.comments.last {
                self.load(before: last.id.id)
            }
        })
        present(alert, animated: true)
    }

    private func reportComment(_ message: EngineMessage) {
        guard let root, message.id.peerId == root.peerId, message.id != root,
              message.author?.id != context.account.peerId, !deleted.contains(message.id) else { return }
        composer.dismissInput()
        context.sharedContext.makeContentReportScreen(context: context, subject: .messages([message.id]),
            forceDark: traitCollection.userInterfaceStyle == .dark, present: { [weak self] screen in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                self.presentAboveSheet(screen)
            }, completion: {}, requestSelectMessages: nil)
    }

    private func showRelationship(_ peer: EnginePeer, in cell: ClipCommentCell) {
        guard filters.showRelationships else { return }
        cell.explainBadge = { [weak self] label in
            guard let self else { return }
            let reason = label == self.tr("Друг", "Friend")
                ? self.tr("В вашей личной переписке нашли ссылку на TikTok. Её могли отправить вы или собеседник.", "A TikTok link was found in your private chat. Either of you may have sent it.")
                : self.tr("У вас есть личная переписка. В проверенных сообщениях мы пока не нашли ссылок на TikTok.", "You have a private chat. We haven’t found any TikTok links in the messages checked.")
            let alert = UIAlertController(title: label, message: reason + "\n\n" + self.tr("Эту метку видите только вы. Отключить её можно в настройках клипов в разделе «Комментарии».", "Only you see this label. Hide labels in Clips Settings → Comments."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: self.tr("Понятно", "OK"), style: .default))
            self.present(alert, animated: true)
        }
        let id = peer.id
        guard id != context.account.peerId, case let .user(user) = peer, user.botInfo == nil, !peer.isDeleted else { return }
        if knownShares.contains(id) {
            cell.badge(tr("Друг", "Friend"))
            return
        }
        cell.badge(relationships[id])
        guard checkedContacts.insert(id).inserted else { return }
        // Only query conversations already in this account's private chat list.
        let local = context.engine.data.get(TelegramEngine.EngineData.Item.Messages.ChatListIndex(id: id))
        relationshipReads.add((local |> take(1) |> deliverOnMainQueue).start(next: { [weak self] index in
            guard let self, index != nil else { return }
            let whereToLook = SearchMessagesLocation.peer(peerId: id, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
            self.relationshipReads.add((self.context.engine.messages.searchMessages(location: whereToLook, query: "tiktok", state: nil, limit: 80)
            |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self else { return }
                if result.0.messages.contains(where: { $0.id.peerId == id && PawlyGramClip.firstPost(in: $0.text) != nil }) {
                    self.markFriend(id)
                    return
                }
                // A just-sent URL may not yet be in Telegram's text search.
                self.relationshipReads.add((self.context.engine.messages.clipHistory(peer: id)
                |> take(1) |> deliverOnMainQueue).start(next: { [weak self] recent in
                    guard let self else { return }
                    if recent.contains(where: { PawlyGramClip.firstPost(in: $0.text) != nil }) {
                        self.markFriend(id)
                    } else if !recent.isEmpty {
                        self.relation(id, text: self.tr("Знакомый", "Known"))
                    }
                }))
            }))
        }))
    }

    private func markFriend(_ id: EnginePeer.Id) {
        knownShares.insert(id)
        foundShare?(id)
        relation(id, text: tr("Друг", "Friend"))
    }

    private func relation(_ id: EnginePeer.Id, text: String) {
        relationships[id] = text
        for case let cell as ClipCommentCell in table.visibleCells where cell.relationPeer == id { cell.badge(text) }
    }

    private func dissolve(_ id: EngineMessage.Id) {
        table.layoutIfNeeded()
        guard view.window != nil,
              let n = displayRows.firstIndex(where: { row in
                  if case let .comment(message, _) = row { return message.id == id }
                  return false
              }), let cell = table.cellForRow(at: IndexPath(row: n, section: 0)),
              !cell.bounds.isEmpty else { return }
        let content = cell.contentView
        let visible = content.convert(content.bounds, to: view).intersection(table.convert(table.bounds, to: view)).intersection(view.bounds)
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, format.scale)
        format.opaque = false
        let origin = content.convert(content.bounds, to: view).origin
        let image = UIGraphicsImageRenderer(size: visible.size, format: format).image { renderer in
            renderer.cgContext.translateBy(x: origin.x - visible.minX, y: origin.y - visible.minY)
            if !content.drawHierarchy(in: content.bounds, afterScreenUpdates: true) {
                content.layer.render(in: renderer.cgContext)
            }
        }

        PGCommentDust.play(image, frame: visible, in: view)
        log?(UIAccessibility.isReduceMotionEnabled ? "Комментарии · удаление без движения" : "Комментарии · распыление")
    }

    private func removeComment(_ message: EngineMessage) {
        guard !posting, canDelete(message), !deleted.contains(message.id) else { return }
        if replyTarget == message.id { cancelReply() }
        dissolve(message.id)
        var positions: [EngineMessage.Id: CGFloat] = [:]
        if !UIAccessibility.isReduceMotionEnabled {
            for path in table.indexPathsForVisibleRows ?? [] where displayRows.indices.contains(path.row) {
                guard case let .comment(item, _) = displayRows[path.row] else { continue }
                positions[item.id] = table.rectForRow(at: path).minY - table.contentOffset.y
            }
        }
        deleted.insert(message.id)
        rebuildRows()
        table.reloadData()
        table.layoutIfNeeded()
        // Parent removal may promote replies and change multiple rows.
        // Match by message ID so a reused cell never inherits a neighbour’s motion.
        for path in table.indexPathsForVisibleRows ?? [] where displayRows.indices.contains(path.row) {
            guard case let .comment(item, _) = displayRows[path.row],
                  let cell = table.cellForRow(at: path), let oldY = positions[item.id] else { continue }
            let delta = oldY - (table.rectForRow(at: path).minY - table.contentOffset.y)
            guard abs(delta) > 0.5 else { continue }
            let shift = CABasicAnimation(keyPath: "position.y")
            shift.isAdditive = true
            shift.fromValue = delta
            shift.toValue = 0
            shift.duration = 0.34
            shift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cell.layer.add(shift, forKey: "clipDeletion")
        }
        let _ = (context.engine.messages.deleteMessagesInteractively(messageIds: [message.id], type: .forEveryone)
        |> deliverOnMainQueue).start(completed: { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                let _ = (self.context.engine.messages.getMessagesLoadIfNecessary([message.id], strategy: .cloud(skipLocal: true))
                |> deliverOnMainQueue).start(next: { [weak self] result in
                    guard let self, case let .result(list) = result else { return }
                    self.deleted.remove(message.id)
                    if list.contains(where: { $0.id == message.id }) {
                        self.show(self.tr("Удаление не подтверждено", "Deletion not confirmed"))
                    } else {
                        let existed = self.comments.contains { $0.id == message.id }
                        self.comments.removeAll { $0.id == message.id }
                        self.reactions[message.id] = nil
                        if existed { self.total = max(0, self.total - 1) }
                        self.updateNavigation()
                        self.updatedCount?(self.total)
                    }
                    self.rebuildRows()
                    self.table.reloadData()
                }, error: { [weak self] _ in
                    self?.deleted.remove(message.id)
                    self?.rebuildRows()
                    self?.table.reloadData()
                })
            }
        })
    }
}

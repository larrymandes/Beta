import UIKit
import AsyncDisplayKit
import Display
import AccountContext
import TelegramCore
import TelegramPresentationData
import SwiftSignalKit
import AvatarNode
import AppBundle
import TextFormat
import TextNodeWithEntities
import EmojiTextAttachmentView
import AttachmentTextInputPanelNode
import ChatPresentationInterfaceState

private enum ClipCommentBody {
    case text(String, [MessageTextEntity])
    case sticker(TelegramMediaFile)
}

private enum ClipCommentRow {
    case pending
    case comment(EngineMessage, Int)
    case moreReplies(EngineMessage.Id)
}

private enum ClipCommentStyle {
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

    static let heartWidth: CGFloat = 48.0
    static let topInset: CGFloat = 6.0
    static let replyButtonHeight: CGFloat = 22.0

    static func avatarSize(depth: Int) -> CGFloat {
        return depth > 0 ? 25.0 : 36.0
    }

    static func avatarX(depth: Int) -> CGFloat {
        return depth > 0 ? 60.0 : 14.0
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
        let trailing = showHeart ? heartWidth + 4.0 : 12.0
        return max(60.0, totalWidth - textX(depth: depth) - trailing)
    }

    static func rowHeight(bodyHeight: CGFloat, depth: Int, actionable: Bool) -> CGFloat {
        let contentBottom = textY(depth: depth) + bodyHeight
        let avatarBottom = topInset + avatarSize(depth: depth)
        if actionable {
            return max(avatarBottom + 8.0, contentBottom + 1.0 + replyButtonHeight + 4.0)
        }
        return max(avatarBottom + 8.0, contentBottom + 8.0)
    }
}

private final class ClipCommentTextContent {
    let layout: TextNodeLayout
    let apply: (TextNodeWithEntities.Arguments?) -> TextNodeWithEntities

    init(layout: TextNodeLayout, apply: @escaping (TextNodeWithEntities.Arguments?) -> TextNodeWithEntities) {
        self.layout = layout
        self.apply = apply
    }
}

private final class ClipCommentCell: UITableViewCell {
    private let avatar = AvatarNode(font: .systemFont(ofSize: 14, weight: .medium))
    private let authorButton = UIButton(type: .custom)
    private let replyButton = UIButton(type: .system)
    private let heartButton = UIButton(type: .system)
    private let threadLine = UIView()
    private var textNode: TextNodeWithEntities?
    private var textContent: ClipCommentTextContent?
    private var stickerView: EmojiTextAttachmentView?
    private var depth: Int = 0
    private var actionable: Bool = false
    private var heart: ClipHeart?

    var onProfile: (() -> Void)?
    var onReply: (() -> Void)?
    var onLike: (() -> Void)?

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

        threadLine.backgroundColor = UIColor(white: 1.0, alpha: 0.10)
        threadLine.layer.cornerRadius = 1.0
        threadLine.isHidden = true
        contentView.addSubview(threadLine)

        avatar.view.isUserInteractionEnabled = true
        avatar.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(profileTapped)))
        contentView.addSubview(avatar.view)

        authorButton.contentHorizontalAlignment = .left
        authorButton.titleLabel?.lineBreakMode = .byTruncatingTail
        authorButton.titleLabel?.font = .systemFont(ofSize: 13.0, weight: .semibold)
        authorButton.addTarget(self, action: #selector(profileTapped), for: .touchUpInside)
        contentView.addSubview(authorButton)

        replyButton.titleLabel?.font = .systemFont(ofSize: 13.0, weight: .semibold)
        replyButton.contentHorizontalAlignment = .left
        replyButton.setTitleColor(.lightGray, for: .normal)
        replyButton.addTarget(self, action: #selector(replyTapped), for: .touchUpInside)
        contentView.addSubview(replyButton)

        heartButton.titleLabel?.font = .systemFont(ofSize: 12.0, weight: .medium)
        heartButton.titleLabel?.adjustsFontSizeToFitWidth = true
        heartButton.titleLabel?.minimumScaleFactor = 0.7
        heartButton.setTitleColor(.lightGray, for: .normal)
        heartButton.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        contentView.addSubview(heartButton)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private func clearContent() {
        textNode?.textNode.view.removeFromSuperview()
        textNode = nil
        textContent = nil
        stickerView?.removeFromSuperview()
        stickerView = nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearContent()
        onProfile = nil
        onReply = nil
        onLike = nil
        heart = nil
        depth = 0
        actionable = false
    }

    func showHeart(_ value: ClipHeart) {
        heart = value
        heartButton.tintColor = value.liked ? .systemPink : .lightGray
        heartButton.setImage(UIImage(systemName: value.liked ? "heart.fill" : "heart"), for: .normal)
        heartButton.setTitle(value.count > 0 ? " " + String(value.count) : nil, for: .normal)
        heartButton.accessibilityValue = String(value.count)
        heartButton.accessibilityTraits = value.liked ? [.button, .selected] : .button
    }

    func display(context: AccountContext, peer: EnginePeer?, name: String, own: Bool, depth: Int, russian: Bool, textContent: ClipCommentTextContent?, stickerFile: TelegramMediaFile?, heart: ClipHeart?, actionable: Bool) {
        onProfile = nil
        onReply = nil
        onLike = nil
        clearContent()
        self.depth = depth
        self.actionable = actionable
        self.heart = actionable ? heart : nil

        let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
        let avatarSize = ClipCommentStyle.avatarSize(depth: depth)
        avatar.setPeer(context: context, theme: theme, peer: peer, displayDimensions: CGSize(width: avatarSize, height: avatarSize))
        avatar.view.isUserInteractionEnabled = peer != nil

        let title = name
        authorButton.setTitle(title, for: .normal)
        authorButton.setTitleColor(own ? .systemBlue : UIColor(white: 1.0, alpha: 0.84), for: .normal)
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
            let node = textContent.apply(TextNodeWithEntities.Arguments(
                context: context,
                cache: context.animationCache,
                renderer: context.animationRenderer,
                placeholderColor: UIColor(white: 1.0, alpha: 0.1),
                attemptSynchronous: true
            ))
            node.visibilityRect = CGRect(origin: .zero, size: textContent.layout.size)
            node.textNode.isUserInteractionEnabled = false
            let view = node.textNode.view
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            view.isOpaque = false
            contentView.insertSubview(view, at: 0)
            self.textNode = node
            self.textContent = textContent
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
            view.isUserInteractionEnabled = false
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
        authorButton.frame = CGRect(x: textX, y: ClipCommentStyle.topInset, width: textWidth, height: 18.0)
        threadLine.isHidden = depth == 0
        threadLine.frame = CGRect(x: 31.0, y: 0.0, width: 1.0, height: max(0.0, bounds.height - 4.0))

        var bodyBottom = textY
        if let textContent = textContent, let textNode = textNode {
            let size = textContent.layout.size
            let view = textNode.textNode.view
            view.frame = CGRect(x: textX, y: textY, width: size.width, height: size.height)
            textNode.visibilityRect = CGRect(x: 0.0, y: 0.0, width: size.width, height: size.height)
            bodyBottom = textY + size.height
        } else if let stickerView = stickerView {
            let size = ClipCommentStyle.stickerSize(depth: depth)
            stickerView.frame = CGRect(x: textX, y: textY, width: size, height: size)
            bodyBottom = textY + size
        }

        replyButton.isHidden = !actionable
        replyButton.frame = CGRect(x: textX, y: bodyBottom + 1.0, width: 120.0, height: ClipCommentStyle.replyButtonHeight)
        heartButton.isHidden = !showHeart
        heartButton.frame = CGRect(x: width - ClipCommentStyle.heartWidth, y: ClipCommentStyle.topInset - 8.0, width: ClipCommentStyle.heartWidth, height: 40.0)
    }
}

// Read replies by channel post. Only write to the matching group thread
// returned by Telegram, never to the channel or the group's general chat.
final class PawlyGramClipComments: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private let context: AccountContext
    private let hearts: ClipHeartWriter
    private var reactions: [EngineMessage.Id: ClipHeart] = [:]
    private var replyTarget: EngineMessage.Id?
    private let replying = UIButton(type: .system)
    var openProfile: ((EnginePeer) -> Void)?
    private let postId: EngineMessage.Id
    private let russian: Bool
    private let table = UITableView(frame: .zero, style: .plain)
    private let feedback = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIRefreshControl()
    private let resolve = MetaDisposable()
    private let history = MetaDisposable()
    private let inputRow = UIView()
    private let localEmojiNote = UILabel()
    private var root: EngineMessage.Id?
    private var comments: [EngineMessage] = []
    private var displayRows: [ClipCommentRow] = []
    private var expandedParents = Set<EngineMessage.Id>()
    private var total: Int
    private var loading = false
    private var more = false
    private var posting = false
    private var pendingText: String?
    private var pendingEntities: [MessageTextEntity] = []
    private var deleted = Set<EngineMessage.Id>()
    private var retryThread = false
    private var retryPage = false
    var updatedCount: ((Int) -> Void)?

    private lazy var composer: AttachmentTextInputPanelNode = {
        let presentation = context.sharedContext.currentPresentationData.with { $0 }
        let state = ChatPresentationInterfaceState(
            chatWallpaper: .builtin(WallpaperSettings()), theme: defaultDarkPresentationTheme,
            preferredGlassType: .default, strings: presentation.strings, dateTimeFormat: presentation.dateTimeFormat,
            nameDisplayOrder: presentation.nameDisplayOrder, limitsConfiguration: context.currentLimitsConfiguration.with { $0 },
            fontSize: presentation.chatFontSize, bubbleCorners: presentation.chatBubbleCorners,
            accountPeerId: context.account.peerId, mode: .standard(.default), chatLocation: .peer(id: postId.peerId),
            subject: nil, greetingData: nil, pendingUnpinnedAllMessages: false, activeGroupCallInfo: nil,
            hasActiveGroupCall: false, threadData: nil, isGeneralThreadClosed: nil, replyMessage: nil,
            accountPeerColor: nil, businessIntro: nil
        )
        let panel = AttachmentTextInputPanelNode(
            context: context, presentationInterfaceState: state, glass: true, customEmojiAvailable: true,
            presentController: { [weak self] screen in self?.showOverlay?(screen) },
            presentInGlobalOverlay: { [weak self] screen in self?.showOverlay?(screen) },
            getNavigationController: { [weak self] in self?.telegramNavigation?() },
            commentMode: true
        )
        panel.sendMessage = { [weak self] _, _ in self?.submit() }
        panel.commentSticker = { [weak self] file in
            guard let self, self.root != nil, !self.posting else { return false }
            self.sendSticker(file)
            return true
        }
        panel.commentInputUpdated = { [weak self] in
            guard let self else { return }
            self.updateSend()
            self.view.setNeedsLayout()
        }
        panel.focusUpdated = { [weak self] focused in
            guard focused, let sheet = self?.navigationController?.sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
            sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
        }
        panel.heightUpdated = { [weak self] _ in self?.view.setNeedsLayout() }
        return panel
    }()

    var showOverlay: ((ViewController) -> Void)?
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
        Self.drafts[draftKey] = state.isEmpty ? nil : (state, replyTarget, replying.title(for: .normal))
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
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
        resolve.dispose()
        history.dispose()
        premiumCheck.dispose()
        emojiLookup.dispose()
    }

    private func tr(_ ru: String, _ en: String) -> String {
        return russian ? ru : en
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        view.backgroundColor = .black

        table.backgroundColor = .black
        table.separatorStyle = .none
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .interactive
        table.contentInsetAdjustmentBehavior = .never
        table.estimatedRowHeight = 72.0
        table.rowHeight = 72.0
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

        replying.titleLabel?.font = .systemFont(ofSize: 14.0, weight: .medium)
        replying.titleLabel?.lineBreakMode = .byTruncatingTail
        replying.contentHorizontalAlignment = .left
        replying.setTitleColor(.lightGray, for: .normal)
        replying.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        replying.tintColor = .lightGray
        replying.addTarget(self, action: #selector(cancelReply), for: .touchUpInside)
        replying.isHidden = true

        inputRow.backgroundColor = .black
        inputRow.addSubview(composer.view)
        composerHeight = inputRow.heightAnchor.constraint(equalToConstant: 56)
        composerHeight?.isActive = true
        premiumCheck.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId))
        |> deliverOnMainQueue).start(next: { [weak self] peer in
            self?.premium = peer?.isPremium == true
            self?.updateSend()
         }))
        if let saved = Self.drafts[draftKey] {
            composer.updateInputTextState(saved.0, animated: false)
            replyTarget = saved.1
            replying.setTitle(saved.2, for: .normal)
            replying.isHidden = saved.1 == nil
        }
        localEmojiNote.text = tr("Без Premium другим отправятся обычные эмодзи", "Without Premium, others will see standard emoji")
        localEmojiNote.font = .preferredFont(forTextStyle: .caption1)
        localEmojiNote.textColor = .secondaryLabel
        localEmojiNote.textAlignment = .center
        localEmojiNote.numberOfLines = 0
        localEmojiNote.isHidden = true
        let stack = UIStackView(arrangedSubviews: [table, feedback, replying, localEmojiNote, inputRow])
        stack.axis = .vertical
        stack.spacing = 0.0
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            spinner.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: table.centerYAnchor)
        ])

        connect()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = view.bounds.width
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
            let size = CGSize(width: width, height: max(240, view.bounds.height - view.safeAreaInsets.top - 72))
            let height = composer.updateLayoutSize(size, keyboardHeight: 0, sideInset: 0, animated: false)
            if let constraint = composerHeight, abs(constraint.constant - height) > 0.5 {
                constraint.constant = height
            }
            composer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        }
    }

    private func show(_ message: String?) {
        feedback.setTitle(message, for: .normal)
        feedback.isHidden = message == nil
    }

    private func connect() {
        root = nil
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
        }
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

    private func load(before: Int32) {
        guard let root else { return }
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
                self.reactions = self.reactions.filter { self.hearts.busy($0.key) }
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
            self.comments = combined
            self.resolveEmoji(combined)
            self.title = self.tr("Комментарии", "Comments") + " · " + String(count)
            self.more = addedAny && self.comments.count < Int(count)
            self.total = Int(count)
            self.updatedCount?(self.total)
            if firstPage && !self.posting {
                self.pendingText = nil
                self.pendingEntities = []
            }
            self.rebuildRows()
            self.table.reloadData()
            if self.comments.isEmpty && self.pendingText == nil {
                self.show(self.tr("Комментариев пока нет", "No comments yet"))
            }
        }))
    }

    private func rebuildRows() {
        let rootId = self.root
        var byId: [EngineMessage.Id: EngineMessage] = [:]
        for message in comments where !deleted.contains(message.id) {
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
        topLevel.sort { $0.id.id > $1.id.id }
        var rows: [ClipCommentRow] = []
        if pendingText != nil {
            rows.append(.pending)
        }
        for parent in topLevel {
            rows.append(.comment(parent, 0))
            let replies = (children[parent.id] ?? []).sorted { $0.id.id < $1.id.id }
            if !replies.isEmpty {
                if replies.count > 1 && !expandedParents.contains(parent.id) {
                    if let first = replies.first {
                        rows.append(.comment(first, 1))
                    }
                    rows.append(.moreReplies(parent.id))
                } else {
                    for reply in replies {
                        rows.append(.comment(reply, 1))
                    }
                }
            }
        }
        displayRows = rows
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

    @objc private func cancelReply() {
        replyTarget = nil
        replying.isHidden = true
    }

    private func beginReply(_ message: EngineMessage, name: String) {
        guard !posting, message.id.peerId == root?.peerId, comments.contains(where: { $0.id == message.id }) else { return }
        replyTarget = message.id
        replying.setTitle(tr("  Ответ для ", "  Replying to ") + name, for: .normal)
        replying.isHidden = false
        composer.activateInput()
    }

    private func like(_ message: EngineMessage, cell: ClipCommentCell) {
        let id = message.id
        guard id.peerId == root?.peerId, comments.contains(where: { $0.id == id }) else { return }
        var state = reactions[id] ?? ClipHeart(message)
        state.liked.toggle()
        state.count = max(0, state.count + (state.liked ? 1 : -1))
        reactions[id] = state
        cell.showHeart(state)
        hearts.set(state.liked, id: id) { [weak self] result in
            guard let self, !self.deleted.contains(id) else { return }
            let actual = result ?? ClipHeart(message)
            self.reactions[id] = actual
            for index in self.table.indexPathsForVisibleRows ?? [] where self.displayRows.indices.contains(index.row) {
                if case let .comment(visible, _) = self.displayRows[index.row], visible.id == id {
                    (self.table.cellForRow(at: index) as? ClipCommentCell)?.showHeart(actual)
                }
            }
            if result == nil || actual.liked != state.liked {
                self.show(self.tr("Telegram не подтвердил реакцию", "Telegram did not confirm the reaction"))
            }
        }
    }

    private func updateSend() {
        replying.isEnabled = !posting
        composer.view.isUserInteractionEnabled = !posting
        let state = composer.inputTextState
        var showNote = false
        if !premium && !state.isEmpty {
            let value = state.inputText
            value.enumerateAttribute(ChatTextInputAttributes.customEmoji, in: NSRange(location: 0, length: value.length)) { attribute, _, stop in
                if attribute != nil { showNote = true; stop.pointee = true }
            }
        }
        localEmojiNote.isHidden = !showNote
        composer.updateSendButtonEnabled(root != nil && !posting && !state.isEmpty, animated: false)
    }

    private func submit() {
        guard let root, !posting, let (text, entities) = draft() else { return }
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
        pendingText = text
        pendingEntities = entities
        composer.updateInputTextState(ChatTextInputState(), animated: false)
        textCache.removeAll()
        rebuildRows()
        updateSend()
        show(nil)
        spinner.stopAnimating()
        table.reloadData()
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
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
            self.expandTarget()
            self.cancelReply()
            self.total = nextTotal
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            self.load(before: 0)
        }, error: { [weak self] _ in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            if let state = self.pendingState { self.composer.updateInputTextState(state, animated: false) }
            self.pendingState = nil
            self.textCache.removeAll()
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            self.show(self.tr("Не удалось отправить. Текст сохранён", "Could not send. Your draft is here"))
        })
    }

    private func sendSticker(_ file: TelegramMediaFile) {
        guard let root = root, !posting else { return }
        history.set(nil)
        loading = false
        refresh.endRefreshing()
        posting = true
        pendingText = tr("Стикер", "Sticker")
        pendingEntities = []
        textCache.removeAll()
        rebuildRows()
        updateSend()
        show(nil)
        spinner.stopAnimating()
        table.reloadData()
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        let onCount = updatedCount
        let nextTotal = total + 1
        let _ = (context.engine.messages.sendSilentChannelComment(replyTo: root, target: replyTarget, media: AnyMediaReference.standalone(media: file))
        |> deliverOnMainQueue).start(next: { [weak self] event in
            guard case .done = event else { return }
            onCount?(nextTotal)
            guard let self else { return }
            self.expandTarget()
            self.cancelReply()
            self.total = nextTotal
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            self.load(before: 0)
        }, error: { [weak self] _ in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            self.show(self.tr("Не удалось отправить стикер", "Could not send the sticker"))
        })
    }

    // MARK: - Comment body

    private func stickerFile(in message: EngineMessage) -> TelegramMediaFile? {
        for media in message.media {
            guard let file = media as? TelegramMediaFile else { continue }
            if file.isSticker || file.isAnimatedSticker || file.isVideoSticker {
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
        if !message.text.isEmpty {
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
        let attributed = stringWithAppliedEntities(
            text,
            entities: entities,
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
        let (layout, apply) = TextNodeWithEntities.asyncLayout(nil)(TextNodeLayoutArguments(
            attributedString: attributed,
            backgroundColor: nil,
            maximumNumberOfLines: 0,
            truncationType: .end,
            constrainedSize: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            alignment: .natural
        ))
        let content = ClipCommentTextContent(layout: layout, apply: apply)
        textCache[key] = content
        return content
    }

    private func rowHeight(for row: ClipCommentRow, width: CGFloat) -> CGFloat {
        switch row {
        case .pending:
            let bodyText = pendingText ?? ""
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: 0, showHeart: false)
            let content = textContent(text: bodyText, entities: pendingEntities, message: nil, width: textWidth, cacheKey: "pending")
            let bodyHeight = content?.layout.size.height ?? 20.0
            return ClipCommentStyle.rowHeight(bodyHeight: bodyHeight, depth: 0, actionable: false)
        case let .comment(message, depth):
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: depth, showHeart: true)
            switch body(for: message) {
            case let .text(text, entities):
                let content = textContent(text: text, entities: entities, message: message, width: textWidth, cacheKey: String(describing: message.id))
                let bodyHeight = content?.layout.size.height ?? 20.0
                return ClipCommentStyle.rowHeight(bodyHeight: bodyHeight, depth: depth, actionable: true)
            case .sticker:
                return ClipCommentStyle.rowHeight(bodyHeight: ClipCommentStyle.stickerSize(depth: depth), depth: depth, actionable: true)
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

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard displayRows.indices.contains(indexPath.row) else { return UITableViewCell() }
        let row = displayRows[indexPath.row]
        switch row {
        case .moreReplies:
            let cell = tableView.dequeueReusableCell(withIdentifier: "More", for: indexPath)
            cell.backgroundColor = .clear
            cell.contentView.backgroundColor = .clear
            cell.selectionStyle = .default
            cell.accessoryType = .none
            cell.indentationLevel = 2
            cell.indentationWidth = 39.0
            cell.textLabel?.text = tr("Показать ещё ответы", "Show more replies")
            cell.textLabel?.font = .systemFont(ofSize: 14.0, weight: .semibold)
            cell.textLabel?.textColor = .systemBlue
            cell.textLabel?.numberOfLines = 1
            cell.textLabel?.textAlignment = .left
            return cell
        case .pending:
            let cell = tableView.dequeueReusableCell(withIdentifier: "Comment", for: indexPath) as? ClipCommentCell ?? ClipCommentCell(style: .default, reuseIdentifier: "Comment")
            let width = tableView.bounds.width > 0.0 ? tableView.bounds.width : view.bounds.width
            let textWidth = ClipCommentStyle.textWidth(totalWidth: width, depth: 0, showHeart: false)
            let content = textContent(text: pendingText ?? "", entities: pendingEntities, message: nil, width: textWidth, cacheKey: "pending")
            cell.display(context: context, peer: nil, name: tr("Вы", "You"), own: true, depth: 0, russian: russian, textContent: content, stickerFile: nil, heart: nil, actionable: false)
            return cell
        case let .comment(message, depth):
            let cell = tableView.dequeueReusableCell(withIdentifier: "Comment", for: indexPath) as? ClipCommentCell ?? ClipCommentCell(style: .default, reuseIdentifier: "Comment")
            let peer = message.author
            let own = peer?.id == context.account.peerId
            let stamp = RelativeDateTimeFormatter()
            stamp.locale = Locale(identifier: russian ? "ru_RU" : "en_US")
            stamp.unitsStyle = .abbreviated
            let age = stamp.localizedString(for: Date(timeIntervalSince1970: Double(message.timestamp)), relativeTo: Date())
            let name = peer?.compactDisplayTitle ?? tr("Пользователь", "User")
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
            cell.display(context: context, peer: peer, name: name + " · " + age, own: own, depth: depth, russian: russian, textContent: content, stickerFile: sticker, heart: heart, actionable: true)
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
        guard displayRows.indices.contains(indexPath.row), case let .moreReplies(parentId) = displayRows[indexPath.row] else { return }
        expandedParents.insert(parentId)
        rebuildRows()
        tableView.reloadData()
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        guard more, !loading, !posting, !retryPage else { return }
        let pendingOffset = pendingText == nil ? 0 : 1
        let nonPendingRow = indexPath.row - pendingOffset
        let nonPendingCount = displayRows.count - pendingOffset
        if nonPendingRow >= nonPendingCount - 5, let last = comments.last {
            load(before: last.id.id)
        }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard displayRows.indices.contains(indexPath.row), case let .comment(message, _) = displayRows[indexPath.row] else { return nil }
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
                if peer.id == self.context.account.peerId {
                    actions.append(UIAction(title: self.tr("Удалить", "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.removeComment(message)
                    })
                }
            }
            return UIMenu(children: actions)
        }
    }

    private func removeComment(_ message: EngineMessage) {
        guard !posting, let root, message.author?.id == context.account.peerId,
              message.id.peerId == root.peerId, message.id != root, !deleted.contains(message.id) else { return }
        if replyTarget == message.id { cancelReply() }
        deleted.insert(message.id)
        rebuildRows()
        table.reloadData()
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
                        self.comments.removeAll { $0.id == message.id }
                        self.reactions[message.id] = nil
                        self.total = max(0, self.total - 1)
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

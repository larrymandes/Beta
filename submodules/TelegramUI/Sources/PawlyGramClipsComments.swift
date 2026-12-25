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
import EntityKeyboard

private struct DraftEntity {
    var range: NSRange
    let fileId: Int64
    let packReference: StickerPackReference?
}

private struct DraftEntitySpec {
    let fileId: Int64
    let packReference: StickerPackReference?
}

private struct ClipPremiumEmoji {
    let file: TelegramMediaFile
    let fileId: Int64
    let alt: String
    let packReference: StickerPackReference?
}

private enum ClipCommentBody {
    case text(String, [MessageTextEntity])
    case sticker(TelegramMediaFile)
}

private enum ClipCommentRow {
    case pending
    case comment(EngineMessage, Int)
    case moreReplies(EngineMessage.Id)
}

private enum ClipPickerTab: Int {
    case emoji = 0
    case stickers = 1
    case premium = 2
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

    static let heartWidth: CGFloat = 58.0
    static let topInset: CGFloat = 8.0
    static let replyButtonHeight: CGFloat = 22.0

    static func avatarSize(depth: Int) -> CGFloat {
        return depth > 0 ? 28.0 : 36.0
    }

    static func avatarX(depth: Int) -> CGFloat {
        return depth > 0 ? 58.0 : 12.0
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
            return max(avatarBottom + 8.0, contentBottom + 4.0 + replyButtonHeight + 4.0)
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

        let title = name + (own ? (russian ? " · Вы" : " · You") : "")
        authorButton.setTitle(title, for: .normal)
        authorButton.setTitleColor(own ? .systemBlue : UIColor(white: 1.0, alpha: 0.6), for: .normal)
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
        threadLine.frame = CGRect(x: 48.0, y: 2.0, width: 2.0, height: max(0.0, bounds.height - 4.0))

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
        replyButton.frame = CGRect(x: textX, y: bodyBottom + 4.0, width: 120.0, height: ClipCommentStyle.replyButtonHeight)
        heartButton.isHidden = !showHeart
        heartButton.frame = CGRect(x: width - ClipCommentStyle.heartWidth, y: ClipCommentStyle.topInset - 8.0, width: ClipCommentStyle.heartWidth, height: 40.0)
    }
}

private final class ClipPickerCell: UICollectionViewCell {
    private let label = UILabel()
    private var emojiView: EmojiTextAttachmentView?
    private var fileId: Int64?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .clear
        backgroundColor = .clear
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 30.0)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        label.isHidden = false
        label.text = nil
        emojiView?.isHidden = true
    }

    func showEmoji(_ text: String) {
        label.isHidden = false
        label.text = text
        emojiView?.isHidden = true
    }

    func showFile(context: AccountContext, file: TelegramMediaFile, pointSize: CGFloat) {
        label.isHidden = true
        label.text = nil
        if let emojiView = emojiView, fileId == file.fileId.id {
            emojiView.isHidden = false
            return
        }
        emojiView?.removeFromSuperview()
        let size = CGSize(width: max(24.0, pointSize), height: max(24.0, pointSize))
        let view = EmojiTextAttachmentView(
            context: context,
            userLocation: .other,
            emoji: ChatTextInputTextCustomEmojiAttribute(
                interactivelySelectedFromPackId: nil,
                fileId: file.fileId.id,
                file: file
            ),
            file: file,
            cache: context.animationCache,
            renderer: context.animationRenderer,
            placeholderColor: UIColor(white: 1.0, alpha: 0.08),
            pointSize: size
        )
        view.isUserInteractionEnabled = false
        view.frame = contentView.bounds.insetBy(dx: 3.0, dy: 3.0)
        contentView.addSubview(view)
        emojiView = view
        fileId = file.fileId.id
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        emojiView?.frame = contentView.bounds.insetBy(dx: 3.0, dy: 3.0)
    }
}

// Read replies by channel post. Only write to the matching group thread
// returned by Telegram, never to the channel or the group's general chat.
final class PawlyGramClipComments: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate, UICollectionViewDataSource, UICollectionViewDelegate {
    private let context: AccountContext
    private let hearts: ClipHeartWriter
    private var reactions: [EngineMessage.Id: ClipHeart] = [:]
    private var replyTarget: EngineMessage.Id?
    private let replying = UIButton(type: .system)
    var openProfile: ((EnginePeer) -> Void)?
    private let postId: EngineMessage.Id
    private let russian: Bool
    private let table = UITableView(frame: .zero, style: .plain)
    private let entry = UITextField()
    private let sendButton = UIButton(type: .custom)
    private let feedback = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIRefreshControl()
    private let resolve = MetaDisposable()
    private let history = MetaDisposable()
    private let stickerPacksDisposable = MetaDisposable()
    private let premiumPacksDisposable = MetaDisposable()

    private let inputRow = UIView()
    private let fieldContainer = UIView()
    private let emojiButton = UIButton(type: .system)
    private let stickerButton = UIButton(type: .system)
    private let pickerPanel = UIView()
    private let pickerContent = UIView()
    private var pickerTabs = UISegmentedControl(items: [])
    private let picker = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var pickerHeight: NSLayoutConstraint?
    private var pickerTab: ClipPickerTab?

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
    private var pendingRawText: String?
    private var pendingRawEntities: [DraftEntity] = []
    private var deleted = Set<EngineMessage.Id>()
    private var retryThread = false
    private var retryPage = false
    var updatedCount: ((Int) -> Void)?

    private var draftEntities: [DraftEntity] = []
    private let emojiItems: [String] = {
        let mapped = EmojiPagerContentComponent.staticEmojiMapping.flatMap { $0.1 }
        if mapped.isEmpty {
            return ["😀", "😂", "❤️", "👍", "🔥", "😍", "🙏", "🎉", "😎", "🥰", "😭", "🤔"]
        }
        return mapped
    }()
    private var stickerFiles: [TelegramMediaFile] = []
    private var premiumEmojis: [ClipPremiumEmoji] = []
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
        stickerPacksDisposable.dispose()
        premiumPacksDisposable.dispose()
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

        inputRow.backgroundColor = UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1.0)
        inputRow.translatesAutoresizingMaskIntoConstraints = false
        let separator = UIView()
        separator.backgroundColor = UIColor(white: 1.0, alpha: 0.12)
        separator.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(separator)

        fieldContainer.backgroundColor = UIColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1.0)
        fieldContainer.layer.cornerRadius = 18.0
        fieldContainer.clipsToBounds = true
        fieldContainer.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(fieldContainer)

        emojiButton.tintColor = .lightGray
        let smileImage = UIImage(bundleImageName: "Chat/Context Menu/Smile")?.withRenderingMode(.alwaysTemplate) ?? UIImage(systemName: "face.smiling")?.withRenderingMode(.alwaysTemplate)
        emojiButton.setImage(smileImage, for: .normal)
        emojiButton.imageView?.contentMode = .scaleAspectFit
        emojiButton.accessibilityLabel = tr("Эмодзи", "Emoji")
        emojiButton.addTarget(self, action: #selector(emojiButtonTapped), for: .touchUpInside)
        emojiButton.translatesAutoresizingMaskIntoConstraints = false
        fieldContainer.addSubview(emojiButton)

        entry.delegate = self
        entry.backgroundColor = .clear
        entry.borderStyle = .none
        entry.textColor = .white
        entry.tintColor = .systemBlue
        entry.font = UIFont.systemFont(ofSize: 16.0)
        entry.attributedPlaceholder = NSAttributedString(string: tr("Комментарий в Telegram", "Comment on Telegram"), attributes: [
            .foregroundColor: UIColor(white: 1.0, alpha: 0.35),
            .font: UIFont.systemFont(ofSize: 16.0)
        ])
        entry.returnKeyType = .send
        entry.enablesReturnKeyAutomatically = true
        entry.addTarget(self, action: #selector(updateSend), for: .editingChanged)
        entry.translatesAutoresizingMaskIntoConstraints = false
        fieldContainer.addSubview(entry)

        stickerButton.tintColor = .lightGray
        let stickerImage = UIImage(bundleImageName: "Chat/Context Menu/Sticker")?.withRenderingMode(.alwaysTemplate) ?? UIImage(systemName: "face.smiling")?.withRenderingMode(.alwaysTemplate)
        stickerButton.setImage(stickerImage, for: .normal)
        stickerButton.imageView?.contentMode = .scaleAspectFit
        stickerButton.accessibilityLabel = tr("Стикеры", "Stickers")
        stickerButton.addTarget(self, action: #selector(stickerButtonTapped), for: .touchUpInside)
        stickerButton.translatesAutoresizingMaskIntoConstraints = false
        fieldContainer.addSubview(stickerButton)

        sendButton.backgroundColor = .systemBlue
        sendButton.layer.cornerRadius = 18.0
        sendButton.accessibilityLabel = tr("Отправить без звука", "Send silently")
        sendButton.addTarget(self, action: #selector(submit), for: .touchUpInside)
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        inputRow.addSubview(sendButton)
        let sendIconView = UIImageView(image: (UIImage(bundleImageName: "Chat/Input/Text/SendIcon") ?? UIImage(systemName: "paperplane.fill"))?.withRenderingMode(.alwaysTemplate))
        sendIconView.tintColor = .white
        sendIconView.contentMode = .scaleAspectFit
        sendIconView.isUserInteractionEnabled = false
        sendIconView.translatesAutoresizingMaskIntoConstraints = false
        sendButton.addSubview(sendIconView)

        NSLayoutConstraint.activate([
            inputRow.heightAnchor.constraint(equalToConstant: 52.0),
            separator.topAnchor.constraint(equalTo: inputRow.topAnchor),
            separator.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),

            fieldContainer.leadingAnchor.constraint(equalTo: inputRow.leadingAnchor, constant: 10.0),
            fieldContainer.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8.0),
            fieldContainer.centerYAnchor.constraint(equalTo: inputRow.centerYAnchor),
            fieldContainer.heightAnchor.constraint(equalToConstant: 36.0),

            emojiButton.leadingAnchor.constraint(equalTo: fieldContainer.leadingAnchor, constant: 2.0),
            emojiButton.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
            emojiButton.widthAnchor.constraint(equalToConstant: 34.0),
            emojiButton.heightAnchor.constraint(equalToConstant: 36.0),

            entry.leadingAnchor.constraint(equalTo: emojiButton.trailingAnchor, constant: 2.0),
            entry.trailingAnchor.constraint(equalTo: stickerButton.leadingAnchor, constant: -2.0),
            entry.topAnchor.constraint(equalTo: fieldContainer.topAnchor),
            entry.bottomAnchor.constraint(equalTo: fieldContainer.bottomAnchor),

            stickerButton.trailingAnchor.constraint(equalTo: fieldContainer.trailingAnchor, constant: -2.0),
            stickerButton.centerYAnchor.constraint(equalTo: fieldContainer.centerYAnchor),
            stickerButton.widthAnchor.constraint(equalToConstant: 34.0),
            stickerButton.heightAnchor.constraint(equalToConstant: 36.0),

            sendButton.trailingAnchor.constraint(equalTo: inputRow.trailingAnchor, constant: -10.0),
            sendButton.centerYAnchor.constraint(equalTo: inputRow.centerYAnchor),
            sendButton.widthAnchor.constraint(equalToConstant: 36.0),
            sendButton.heightAnchor.constraint(equalToConstant: 36.0),

            sendIconView.centerXAnchor.constraint(equalTo: sendButton.centerXAnchor),
            sendIconView.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
            sendIconView.widthAnchor.constraint(equalToConstant: 22.0),
            sendIconView.heightAnchor.constraint(equalToConstant: 22.0)
        ])

        pickerPanel.backgroundColor = UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1.0)
        pickerPanel.clipsToBounds = true
        pickerPanel.translatesAutoresizingMaskIntoConstraints = false
        pickerContent.backgroundColor = .clear
        pickerContent.translatesAutoresizingMaskIntoConstraints = false
        pickerPanel.addSubview(pickerContent)

        pickerTabs = UISegmentedControl(items: [tr("Эмодзи", "Emoji"), tr("Стикеры", "Stickers"), tr("Премиум", "Premium")])
        pickerTabs.selectedSegmentIndex = 0
        pickerTabs.selectedSegmentTintColor = UIColor(white: 1.0, alpha: 0.16)
        pickerTabs.backgroundColor = UIColor(white: 1.0, alpha: 0.06)
        pickerTabs.setTitleTextAttributes([
            .foregroundColor: UIColor(white: 1.0, alpha: 0.6),
            .font: UIFont.systemFont(ofSize: 13.0, weight: .medium)
        ], for: .normal)
        pickerTabs.setTitleTextAttributes([
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 13.0, weight: .semibold)
        ], for: .selected)
        pickerTabs.addTarget(self, action: #selector(pickerTabChanged), for: .valueChanged)
        pickerTabs.translatesAutoresizingMaskIntoConstraints = false
        pickerContent.addSubview(pickerTabs)

        picker.backgroundColor = .clear
        picker.dataSource = self
        picker.delegate = self
        picker.alwaysBounceVertical = true
        picker.showsVerticalScrollIndicator = false
        picker.register(ClipPickerCell.self, forCellWithReuseIdentifier: "Picker")
        picker.translatesAutoresizingMaskIntoConstraints = false
        pickerContent.addSubview(picker)

        NSLayoutConstraint.activate([
            pickerContent.topAnchor.constraint(equalTo: pickerPanel.topAnchor),
            pickerContent.leadingAnchor.constraint(equalTo: pickerPanel.leadingAnchor),
            pickerContent.trailingAnchor.constraint(equalTo: pickerPanel.trailingAnchor),
            pickerContent.heightAnchor.constraint(equalToConstant: 290.0),

            pickerTabs.topAnchor.constraint(equalTo: pickerContent.topAnchor, constant: 8.0),
            pickerTabs.leadingAnchor.constraint(equalTo: pickerContent.leadingAnchor, constant: 10.0),
            pickerTabs.trailingAnchor.constraint(equalTo: pickerContent.trailingAnchor, constant: -10.0),
            pickerTabs.heightAnchor.constraint(equalToConstant: 34.0),

            picker.topAnchor.constraint(equalTo: pickerTabs.bottomAnchor, constant: 4.0),
            picker.leadingAnchor.constraint(equalTo: pickerContent.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: pickerContent.trailingAnchor),
            picker.bottomAnchor.constraint(equalTo: pickerContent.bottomAnchor)
        ])
        let heightConstraint = pickerPanel.heightAnchor.constraint(equalToConstant: 0.0)
        heightConstraint.isActive = true
        pickerHeight = heightConstraint

        let stack = UIStackView(arrangedSubviews: [table, feedback, replying, inputRow, pickerPanel])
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

        loadPickerPacks()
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
        if pickerTab != nil {
            updatePickerLayout()
        }
    }

    private func loadPickerPacks() {
        stickerPacksDisposable.set((context.engine.itemCollections.allItems(namespace: Namespaces.ItemCollection.CloudStickerPacks)
        |> deliverOnMainQueue).start(next: { [weak self] items in
            guard let self else { return }
            var seen = Set<Int64>()
            var files: [TelegramMediaFile] = []
            for rawItem in items {
                guard let item = rawItem as? StickerPackItem else { continue }
                let file = item.file._parse()
                guard file.isSticker || file.isAnimatedSticker || file.isVideoSticker else { continue }
                if seen.insert(file.fileId.id).inserted {
                    files.append(file)
                    self.emojiFiles[EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: file.fileId.id)] = file
                }
            }
            self.stickerFiles = files
            if self.pickerTab == .stickers {
                self.picker.reloadData()
            }
        }))
        premiumPacksDisposable.set((context.engine.itemCollections.allItems(namespace: Namespaces.ItemCollection.CloudEmojiPacks)
        |> deliverOnMainQueue).start(next: { [weak self] items in
            guard let self else { return }
            var seen = Set<Int64>()
            var emojis: [ClipPremiumEmoji] = []
            for rawItem in items {
                guard let item = rawItem as? StickerPackItem else { continue }
                let file = item.file._parse()
                var alt: String?
                var packReference: StickerPackReference?
                for attribute in file.attributes {
                    if case let .CustomEmoji(_, _, attributeAlt, attributePack) = attribute {
                        alt = attributeAlt
                        packReference = attributePack
                        break
                    }
                }
                guard let alt = alt, !alt.isEmpty else { continue }
                if seen.insert(file.fileId.id).inserted {
                    emojis.append(ClipPremiumEmoji(file: file, fileId: file.fileId.id, alt: alt, packReference: packReference))
                    self.emojiFiles[EngineMedia.Id(namespace: Namespaces.Media.CloudFile, id: file.fileId.id)] = file
                }
            }
            self.premiumEmojis = emojis
            if self.pickerTab == .premium {
                self.picker.reloadData()
            }
        }))
    }

    private func updatePickerLayout() {
        guard let layout = picker.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let width = picker.bounds.width > 0.0 ? picker.bounds.width : view.bounds.width
        guard width > 0.0 else { return }
        let columns: CGFloat = pickerTab == .emoji ? 6.0 : 4.0
        let inset: CGFloat = 10.0
        let spacing: CGFloat = 6.0
        let available = max(0.0, width - inset * 2.0 - spacing * (columns - 1.0))
        let item = floor(available / columns)
        guard item > 0.0 else { return }
        let itemSize = CGSize(width: item, height: item)
        let sectionInset = UIEdgeInsets(top: 8.0, left: inset, bottom: 8.0, right: inset)
        if layout.itemSize != itemSize || layout.minimumInteritemSpacing != spacing || layout.minimumLineSpacing != spacing || layout.sectionInset != sectionInset {
            layout.itemSize = itemSize
            layout.minimumInteritemSpacing = spacing
            layout.minimumLineSpacing = spacing
            layout.sectionInset = sectionInset
            layout.invalidateLayout()
        }
    }

    @objc private func pickerTabChanged() {
        guard let tab = ClipPickerTab(rawValue: pickerTabs.selectedSegmentIndex) else { return }
        pickerTab = tab
        picker.reloadData()
        updatePickerLayout()
    }

    @objc private func emojiButtonTapped() {
        setPicker(pickerTab == .emoji ? nil : .emoji, animated: true)
    }

    @objc private func stickerButtonTapped() {
        setPicker((pickerTab == .stickers || pickerTab == .premium) ? nil : .stickers, animated: true)
    }

    private func setPicker(_ tab: ClipPickerTab?, animated: Bool) {
        if pickerTab == tab && tab == nil {
            return
        }
        pickerTab = tab
        if let tab = tab {
            if entry.isFirstResponder {
                entry.resignFirstResponder()
            }
            pickerTabs.selectedSegmentIndex = tab.rawValue
            pickerHeight?.constant = 290.0
            picker.reloadData()
            updatePickerLayout()
        } else {
            pickerHeight?.constant = 0.0
        }
        let changes: () -> Void = { [weak self] in
            _ = self?.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0.0, options: [.beginFromCurrentState, .curveEaseOut], animations: changes, completion: nil)
        } else {
            changes()
        }
    }

    private func hidePicker(animated: Bool) {
        guard pickerTab != nil else { return }
        pickerTab = nil
        pickerHeight?.constant = 0.0
        let changes: () -> Void = { [weak self] in
            _ = self?.view.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.22, delay: 0.0, options: [.beginFromCurrentState, .curveEaseOut], animations: changes, completion: nil)
        } else {
            changes()
        }
    }

    // MARK: - Draft editing

    private func currentSelection() -> (location: Int, length: Int) {
        let ns = (entry.text ?? "") as NSString
        guard entry.isFirstResponder, let selected = entry.selectedTextRange else {
            return (ns.length, 0)
        }
        let start = entry.offset(from: entry.beginningOfDocument, to: selected.start)
        let end = entry.offset(from: entry.beginningOfDocument, to: selected.end)
        let location = max(0, min(start, ns.length))
        let upper = max(location, min(end, ns.length))
        return (location, upper - location)
    }

    private func insertDraftText(_ text: String, entity: DraftEntitySpec?) {
        guard !posting, !text.isEmpty else { return }
        let ns = (entry.text ?? "") as NSString
        let currentLength = ns.length
        let selection = currentSelection()
        let location = min(selection.location, currentLength)
        let length = min(selection.length, currentLength - location)
        let range = NSRange(location: location, length: length)
        let insertedLength = text.utf16.count
        let delta = insertedLength - length
        let rangeEnd = NSMaxRange(range)
        var updated: [DraftEntity] = []
        for existing in draftEntities {
            let start = existing.range.location
            let end = NSMaxRange(existing.range)
            if length > 0 {
                if start < rangeEnd && end > location {
                    continue
                }
            } else if location > start && location < end {
                continue
            }
            if start >= rangeEnd {
                updated.append(DraftEntity(range: NSRange(location: start + delta, length: existing.range.length), fileId: existing.fileId, packReference: existing.packReference))
            } else {
                updated.append(existing)
            }
        }
        if let entity = entity {
            updated.append(DraftEntity(range: NSRange(location: location, length: insertedLength), fileId: entity.fileId, packReference: entity.packReference))
        }
        updated.sort { $0.range.location < $1.range.location }
        entry.text = ns.replacingCharacters(in: range, with: text)
        draftEntities = updated
        if entry.isFirstResponder {
            let caret = location + insertedLength
            if let position = entry.position(from: entry.beginningOfDocument, offset: caret) {
                entry.selectedTextRange = entry.textRange(from: position, to: position)
            }
        }
        updateSend()
    }

    private func trimmedDraft() -> (text: String, entities: [MessageTextEntity])? {
        let raw = entry.text ?? ""
        let ns = raw as NSString
        let length = ns.length
        guard length > 0 else { return nil }
        let whitespace = CharacterSet.whitespacesAndNewlines
        let fullRange = NSRange(location: 0, length: length)
        let first = ns.rangeOfCharacter(from: whitespace.inverted, options: [], range: fullRange)
        let last = ns.rangeOfCharacter(from: whitespace.inverted, options: [.backwards], range: fullRange)
        guard first.location != NSNotFound, last.location != NSNotFound else { return nil }
        let start = first.location
        let end = NSMaxRange(last)
        guard end > start else { return nil }
        let text = ns.substring(with: NSRange(location: start, length: end - start))
        var entities: [MessageTextEntity] = []
        for draft in draftEntities.sorted(by: { $0.range.location < $1.range.location }) {
            let lower = draft.range.location
            let upper = NSMaxRange(draft.range)
            guard lower >= start, upper <= end, upper > lower else { continue }
            let range = (lower - start) ..< (upper - start)
            entities.append(MessageTextEntity(range: range, type: .CustomEmoji(stickerPack: draft.packReference, fileId: draft.fileId)))
        }
        return (text, entities)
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
        resolve.set((context.engine.messages.fetchChannelReplyThreadMessage(messageId: postId, atMessageId: nil)
        |> deliverOnMainQueue).start(next: { [weak self] thread in
            guard let self else { return }
            guard thread.isChannelPost, thread.channelMessageId == self.postId,
                  let id = thread.effectiveMessageId, id.peerId != self.postId.peerId, id.id > 0 else {
                self.unavailable()
                return
            }
            self.root = id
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
        history.set((context.engine.messages.channelPostComments(postId: postId, before: before)
        |> deliverOnMainQueue).start(next: { [weak self] page in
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
            let previous = firstPage ? [] : self.comments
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

    @objc private func cancelReply() {
        replyTarget = nil
        replying.isHidden = true
    }

    private func beginReply(_ message: EngineMessage, name: String) {
        guard !posting, message.id.peerId == root?.peerId, comments.contains(where: { $0.id == message.id }) else { return }
        replyTarget = message.id
        replying.setTitle(tr("  Ответ для ", "  Replying to ") + name, for: .normal)
        replying.isHidden = false
        hidePicker(animated: false)
        entry.becomeFirstResponder()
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

    @objc private func updateSend() {
        replying.isEnabled = !posting
        entry.isEnabled = !posting
        emojiButton.isEnabled = !posting
        stickerButton.isEnabled = !posting
        pickerTabs.isEnabled = !posting
        picker.isUserInteractionEnabled = !posting
        let text = (entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        sendButton.isEnabled = root != nil && !posting && !text.isEmpty
        sendButton.alpha = sendButton.isEnabled ? 1.0 : 0.4
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        hidePicker(animated: false)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return false
    }

    private func deleteDraftEntity(_ index: Int, ns: NSString) {
        let entity = draftEntities.remove(at: index)
        let entityRange = entity.range
        let result = ns.replacingCharacters(in: entityRange, with: "")
        draftEntities = draftEntities.map { item in
            if item.range.location >= NSMaxRange(entityRange) {
                return DraftEntity(range: NSRange(location: item.range.location - entityRange.length, length: item.range.length), fileId: item.fileId, packReference: item.packReference)
            }
            return item
        }
        entry.text = result
        let resultLength = (result as NSString).length
        let target = max(0, min(entityRange.location, resultLength))
        if let position = entry.position(from: entry.beginningOfDocument, offset: target) {
            entry.selectedTextRange = entry.textRange(from: position, to: position)
        }
        updateSend()
    }

    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
        let ns = (textField.text ?? "") as NSString
        let currentLength = ns.length
        let location = max(0, min(range.location, currentLength))
        let length = max(0, min(range.length, currentLength - location))
        let safeRange = NSRange(location: location, length: length)
        let rangeEnd = NSMaxRange(safeRange)

        // Deleting a tracked custom emoji removes the whole glyph instead of
        // leaving half of its fallback character behind.
        if string.isEmpty {
            if length == 0, let index = draftEntities.firstIndex(where: { NSMaxRange($0.range) == location && $0.range.length > 0 }) {
                deleteDraftEntity(index, ns: ns)
                return false
            }
            if length > 0, let index = draftEntities.firstIndex(where: { location >= $0.range.location && rangeEnd <= NSMaxRange($0.range) }) {
                deleteDraftEntity(index, ns: ns)
                return false
            }
        }

        let insertedLength = string.utf16.count
        let delta = insertedLength - length
        var updated: [DraftEntity] = []
        for existing in draftEntities {
            let start = existing.range.location
            let end = NSMaxRange(existing.range)
            if length > 0 {
                if start < rangeEnd && end > location {
                    continue
                }
            } else if location > start && location < end {
                continue
            }
            if start >= rangeEnd {
                updated.append(DraftEntity(range: NSRange(location: start + delta, length: existing.range.length), fileId: existing.fileId, packReference: existing.packReference))
            } else {
                updated.append(existing)
            }
        }
        draftEntities = updated
        return true
    }

    @objc private func submit() {
        guard let root = root, !posting else { return }
        guard let draft = trimmedDraft() else { return }
        guard draft.text.utf16.count <= 4096 else {
            show(tr("Комментарий слишком длинный", "Comment is too long"))
            return
        }
        let rawText = entry.text ?? ""
        let rawEntities = draftEntities
        // A pre-send page could otherwise overwrite the refreshed first page.
        history.set(nil)
        loading = false
        refresh.endRefreshing()
        posting = true
        pendingText = draft.text
        pendingEntities = draft.entities
        pendingRawText = rawText
        pendingRawEntities = rawEntities
        entry.text = nil
        draftEntities = []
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
        let _ = (context.engine.messages.sendSilentChannelComment(replyTo: root, target: replyTarget, text: draft.text, entities: draft.entities)
        |> deliverOnMainQueue).start(next: { [weak self] event in
            guard case .done = event else { return }
            onCount?(nextTotal)
            guard let self else { return }
            self.cancelReply()
            self.total = nextTotal
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            self.pendingRawText = nil
            self.pendingRawEntities = []
            self.rebuildRows()
            self.updateSend()
            self.table.reloadData()
            self.load(before: 0)
        }, error: { [weak self] _ in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.pendingEntities = []
            if let rawText = self.pendingRawText {
                self.entry.text = rawText
            }
            self.draftEntities = self.pendingRawEntities
            self.pendingRawText = nil
            self.pendingRawEntities = []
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
        pendingRawText = nil
        pendingRawEntities = []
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
        case let .pending:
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
            let name = peer?.debugDisplayTitle ?? tr("Пользователь", "User")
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
            cell.display(context: context, peer: peer, name: name, own: own, depth: depth, russian: russian, textContent: content, stickerFile: sticker, heart: heart, actionable: true)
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

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !posting, displayRows.indices.contains(indexPath.row), case let .comment(message, _) = displayRows[indexPath.row], message.author?.id == context.account.peerId,
              let root = root, message.id.peerId == root.peerId, message.id != root else { return nil }
        let action = UIContextualAction(style: .destructive, title: tr("Удалить", "Delete")) { [weak self] _, _, done in
            guard let self, !self.posting, self.comments.contains(where: { $0.id == message.id }) else {
                done(false)
                return
            }
            if self.replyTarget == message.id {
                self.cancelReply()
            }
            self.deleted.insert(message.id)
            self.comments.removeAll(where: { $0.id == message.id })
            self.reactions.removeValue(forKey: message.id)
            self.total = max(0, self.total - 1)
            self.updatedCount?(self.total)
            self.rebuildRows()
            done(true)
            self.table.reloadData()
            if self.comments.isEmpty && self.pendingText == nil {
                self.show(self.tr("Комментариев пока нет", "No comments yet"))
            }
            let _ = self.context.engine.messages.deleteMessagesInteractively(messageIds: [message.id], type: .forEveryone).start()
        }
        let config = UISwipeActionsConfiguration(actions: [action])
        config.performsFirstActionWithFullSwipe = false
        return config
    }

    // MARK: - Picker collection view

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch pickerTab {
        case .emoji:
            return emojiItems.count
        case .stickers:
            return stickerFiles.count
        case .premium:
            return premiumEmojis.count
        case .none:
            return 0
        }
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Picker", for: indexPath) as? ClipPickerCell ?? ClipPickerCell(frame: .zero)
        let itemSize = (collectionView.collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize ?? CGSize(width: 48.0, height: 48.0)
        let point = max(32.0, min(itemSize.width, itemSize.height))
        switch pickerTab {
        case .emoji:
            if emojiItems.indices.contains(indexPath.item) {
                cell.showEmoji(emojiItems[indexPath.item])
            }
        case .stickers:
            if stickerFiles.indices.contains(indexPath.item) {
                cell.showFile(context: context, file: stickerFiles[indexPath.item], pointSize: point)
            }
        case .premium:
            if premiumEmojis.indices.contains(indexPath.item) {
                cell.showFile(context: context, file: premiumEmojis[indexPath.item].file, pointSize: point)
            }
        case .none:
            break
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        switch pickerTab {
        case .emoji:
            if emojiItems.indices.contains(indexPath.item) {
                insertDraftText(emojiItems[indexPath.item], entity: nil)
            }
        case .stickers:
            if stickerFiles.indices.contains(indexPath.item) {
                sendSticker(stickerFiles[indexPath.item])
            }
        case .premium:
            if premiumEmojis.indices.contains(indexPath.item) {
                let item = premiumEmojis[indexPath.item]
                insertDraftText(item.alt, entity: DraftEntitySpec(fileId: item.fileId, packReference: item.packReference))
            }
        case .none:
            break
        }
    }
}

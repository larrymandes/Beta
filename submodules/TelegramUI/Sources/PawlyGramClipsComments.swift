import UIKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import SwiftSignalKit
import AvatarNode

private final class ClipCommentCell: UITableViewCell {
    private let avatar = AvatarNode(font: .systemFont(ofSize: 14, weight: .medium))
    private let author = UILabel()
    private let body = UILabel()
    private let reply = UIButton(type: .system)
    private let heart = UIButton(type: .system)
    private let profile = UIButton(type: .custom)
    var onProfile: (() -> Void)?
    var onReply: (() -> Void)?
    var onLike: (() -> Void)?

    @objc private func openProfile() { onProfile?() }
    @objc private func replyTapped() { onReply?() }
    @objc private func likeTapped() { onLike?() }


    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        author.font = .systemFont(ofSize: 13, weight: .semibold)
        body.font = .systemFont(ofSize: 16)
        body.numberOfLines = 0
        body.textColor = .white
        reply.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        reply.contentHorizontalAlignment = .left
        reply.setTitleColor(.lightGray, for: .normal)
        reply.addTarget(self, action: #selector(replyTapped), for: .touchUpInside)
        heart.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        heart.titleLabel?.adjustsFontSizeToFitWidth = true
        heart.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)
        profile.addTarget(self, action: #selector(openProfile), for: .touchUpInside)
        let text = UIStackView(arrangedSubviews: [author, body, reply])
        text.axis = .vertical
        text.spacing = 3
        text.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(text)
        contentView.addSubview(avatar.view)
        for button in [heart, profile] {
            button.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(button)
        }
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 9),
            text.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -9),
            text.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 56),
            text.trailingAnchor.constraint(equalTo: heart.leadingAnchor, constant: -4),
            heart.widthAnchor.constraint(equalToConstant: 65),
            heart.heightAnchor.constraint(equalToConstant: 44),
            heart.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            heart.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            profile.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            profile.trailingAnchor.constraint(equalTo: author.trailingAnchor),
            profile.topAnchor.constraint(equalTo: contentView.topAnchor),
            profile.bottomAnchor.constraint(equalTo: author.bottomAnchor, constant: 2)
        ])
    }

    required init?(coder: NSCoder) { return nil }

    func showHeart(_ value: ClipHeart) {
        heart.tintColor = value.liked ? .systemPink : .lightGray
        heart.setImage(UIImage(systemName: value.liked ? "heart.fill" : "heart"), for: .normal)
        heart.setTitle(value.count > 0 ? " " + String(value.count) : nil, for: .normal)
        heart.accessibilityValue = String(value.count)
        heart.accessibilityTraits = value.liked ? [.button, .selected] : .button
    }

    func display(context: AccountContext, peer: EnginePeer?, name: String, text: String, own: Bool, russian: Bool, value: ClipHeart?) {
        onProfile = nil
        onReply = nil
        onLike = nil
        reply.isHidden = value == nil
        heart.isHidden = value == nil
        profile.isHidden = peer == nil
        profile.accessibilityLabel = name
        reply.setTitle(russian ? "Ответить" : "Reply", for: .normal)
        heart.accessibilityLabel = russian ? "Нравится" : "Like"
        if let value { showHeart(value) }
        author.text = name
        author.textColor = own ? .systemBlue : .secondaryLabel
        body.text = text
        let theme = context.sharedContext.currentPresentationData.with { $0 }.theme
        avatar.frame = CGRect(x: 10, y: 10, width: 36, height: 36)
        avatar.view.isUserInteractionEnabled = true
        if avatar.view.gestureRecognizers?.isEmpty != false {
            avatar.view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(openProfile)))
        }
        avatar.setPeer(context: context, theme: theme, peer: peer, displayDimensions: CGSize(width: 36, height: 36))
    }
}

// Read replies by channel post. Only write to the matching group thread
// returned by Telegram, never to the channel or the group's general chat.
final class PawlyGramClipComments: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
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
    private let send = UIButton(type: .custom)
    private let feedback = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let refresh = UIRefreshControl()
    private let resolve = MetaDisposable()
    private let history = MetaDisposable()
    private var root: EngineMessage.Id?
    private var rows: [EngineMessage] = []
    private var total: Int
    private var loading = false
    private var more = false
    private var posting = false
    private var pendingText: String?
    private var deleted = Set<EngineMessage.Id>()
    private var retryThread = false
    private var retryPage = false
    var updatedCount: ((Int) -> Void)?

    init(context: AccountContext, hearts: ClipHeartWriter, postId: EngineMessage.Id, count: Int, russian: Bool) {
        self.context = context
        self.hearts = hearts
        self.postId = postId
        self.total = count
        self.russian = russian
        super.init(nibName: nil, bundle: nil)
        title = tr("Комментарии", "Comments")
    }

    required init?(coder: NSCoder) { return nil }

    deinit {
        resolve.dispose()
        history.dispose()
    }

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        view.backgroundColor = .black
        table.backgroundColor = .black
        replying.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        replying.titleLabel?.lineBreakMode = .byTruncatingTail
        replying.contentHorizontalAlignment = .left
        replying.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        replying.addTarget(self, action: #selector(cancelReply), for: .touchUpInside)
        replying.isHidden = true
        table.register(ClipCommentCell.self, forCellReuseIdentifier: "Comment")
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .none
        table.keyboardDismissMode = .interactive
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 65
        table.refreshControl = refresh
        refresh.addTarget(self, action: #selector(reload), for: .valueChanged)
        entry.delegate = self
        entry.placeholder = tr("Комментарий в Telegram", "Comment on Telegram")
        entry.backgroundColor = .secondarySystemBackground
        entry.layer.cornerRadius = 20
        entry.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        entry.leftViewMode = .always
        entry.returnKeyType = .send
        entry.enablesReturnKeyAutomatically = true
        entry.addTarget(self, action: #selector(updateSend), for: .editingChanged)
        send.backgroundColor = .systemBlue
        send.layer.cornerRadius = 21
        send.tintColor = .white
        let icon = UIImageView(image: (UIImage(named: "Chat/Input/Text/SendIcon") ?? UIImage(systemName: "paperplane.fill"))?.withRenderingMode(.alwaysTemplate))
        icon.frame = CGRect(x: 9, y: 9, width: 24, height: 24)
        icon.contentMode = .scaleAspectFit
        send.addSubview(icon)
        send.accessibilityLabel = tr("Отправить без звука", "Send silently")
        send.addTarget(self, action: #selector(submit), for: .touchUpInside)
        feedback.titleLabel?.font = .systemFont(ofSize: 14)
        feedback.titleLabel?.numberOfLines = 0
        feedback.titleLabel?.textAlignment = .center
        feedback.addTarget(self, action: #selector(retry), for: .touchUpInside)
        let compose = UIStackView(arrangedSubviews: [entry, send])
        compose.alignment = .center
        compose.spacing = 8
        let stack = UIStackView(arrangedSubviews: [table, feedback, replying, compose])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        view.addSubview(spinner)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: table.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: table.centerYAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            compose.heightAnchor.constraint(equalToConstant: 44),
            entry.heightAnchor.constraint(equalToConstant: 40),
            send.widthAnchor.constraint(equalToConstant: 42),
            send.heightAnchor.constraint(equalTo: send.widthAnchor)
        ])
        connect()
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
        if retryThread { connect() }
        else if retryPage { reload() }
    }

    @objc private func reload() {
        guard !posting else { refresh.endRefreshing(); return }
        if root == nil { connect() } else { load(before: 0) }
    }

    private func load(before: Int32) {
        guard let root else { return }
        loading = true
        retryPage = false
        show(nil)
        if rows.isEmpty && pendingText == nil { spinner.startAnimating() }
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
            if firstPage { self.reactions = self.reactions.filter { self.hearts.busy($0.key) } }
            for message in batch where !self.hearts.busy(message.id) {
                self.reactions[message.id] = ClipHeart(message)
            }
            let previous = firstPage ? [] : self.rows
            let ids = Set(previous.map { $0.id })
            let additions = batch.filter { !ids.contains($0.id) }
            self.rows = (previous + additions).sorted { $0.id.id > $1.id.id }
            self.more = !additions.isEmpty && self.rows.count < Int(count)
            self.total = Int(count)
            self.updatedCount?(self.total)
            if firstPage && !self.posting { self.pendingText = nil }
            self.table.reloadData()
            if self.rows.isEmpty && self.pendingText == nil {
                self.show(self.tr("Комментариев пока нет", "No comments yet"))
            }
        }))
    }

    @objc private func cancelReply() {
        replyTarget = nil
        replying.isHidden = true
    }

    private func beginReply(_ message: EngineMessage, name: String) {
        guard !posting, message.id.peerId == root?.peerId, rows.contains(where: { $0.id == message.id }) else { return }
        replyTarget = message.id
        replying.setTitle(tr("  Ответ для ", "  Replying to ") + name, for: .normal)
        replying.isHidden = false
        entry.becomeFirstResponder()
    }

    private func like(_ message: EngineMessage, cell: ClipCommentCell) {
        let id = message.id
        guard id.peerId == root?.peerId, rows.contains(where: { $0.id == id }) else { return }
        var state = reactions[id] ?? ClipHeart(message)
        state.liked.toggle()
        state.count = max(0, state.count + (state.liked ? 1 : -1))
        reactions[id] = state
        cell.showHeart(state)
        hearts.set(state.liked, id: id) { [weak self] result in
            guard let self, !self.deleted.contains(id) else { return }
            let actual = result ?? ClipHeart(message)
            self.reactions[id] = actual
            for index in self.table.indexPathsForVisibleRows ?? [] where self.row(at: index)?.id == id {
                (self.table.cellForRow(at: index) as? ClipCommentCell)?.showHeart(actual)
            }
            if result == nil || actual.liked != state.liked {
                self.show(self.tr("Telegram не подтвердил реакцию", "Telegram did not confirm the reaction"))
            }
        }
    }

    private var draft: String {
        (entry.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @objc private func updateSend() {
        replying.isEnabled = !posting
        entry.isEnabled = !posting
        send.isEnabled = root != nil && !posting && !draft.isEmpty
        send.alpha = send.isEnabled ? 1 : 0.45
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        submit()
        return false
    }

    @objc private func submit() {
        let text = draft
        guard let root, !text.isEmpty, !posting else { return }
        guard text.utf16.count <= 4096 else {
            show(tr("Комментарий слишком длинный", "Comment is too long"))
            return
        }
        // A pre-send page could otherwise overwrite the refreshed first page.
        history.set(nil)
        loading = false
        refresh.endRefreshing()
        posting = true
        pendingText = text
        entry.text = nil
        updateSend()
        show(nil)
        spinner.stopAnimating()
        table.reloadData()
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
        let onCount = updatedCount
        let nextTotal = total + 1
        // The network send must survive dismissal of the sheet. No automatic
        // resubmission on refresh, and only the server's .done counts as sent.
        let _ = (context.engine.messages.sendSilentChannelComment(replyTo: root, target: replyTarget, text: text)
        |> deliverOnMainQueue).start(next: { [weak self] event in
            guard case .done = event else { return }
            onCount?(nextTotal)
            guard let self else { return }
            self.cancelReply()
            self.total = nextTotal
            self.posting = false
            self.updateSend()
            self.load(before: 0)
        }, error: { [weak self] _ in
            guard let self else { return }
            self.posting = false
            self.pendingText = nil
            self.entry.text = text
            self.updateSend()
            self.table.reloadData()
            self.show(self.tr("Не удалось отправить. Текст сохранён", "Could not send. Your draft is here"))
        })
    }

    private func row(at index: IndexPath) -> EngineMessage? {
        let i = index.row - (pendingText == nil ? 0 : 1)
        return rows.indices.contains(i) ? rows[i] : nil
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count + (pendingText == nil ? 0 : 1)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "Comment", for: indexPath) as? ClipCommentCell else { return UITableViewCell() }
        if let message = row(at: indexPath) {
            let peer = message.author
            let own = peer?.id == context.account.peerId
            let name = peer?.debugDisplayTitle ?? tr("Пользователь", "User")
            var title = name + (own ? tr(" · Вы", " · You") : "")
            if let parent = message.attributes.compactMap({ $0 as? ReplyMessageAttribute }).first?.messageId, parent != root {
                let to = rows.first(where: { $0.id == parent })?.author?.debugDisplayTitle
                title += " → " + (to ?? tr("Комментарий", "Comment"))
            }
            cell.display(context: context, peer: peer, name: title,
                text: message.text.isEmpty ? tr("Вложение", "Attachment") : message.text, own: own, russian: russian,
                value: reactions[message.id] ?? ClipHeart(message))
            cell.onProfile = { [weak self] in
                guard let self, let peer, let open = self.openProfile else { return }
                self.dismiss(animated: true) { open(peer) }
            }
            cell.onReply = { [weak self] in self?.beginReply(message, name: name) }
            cell.onLike = { [weak self, weak cell] in
                if let cell { self?.like(message, cell: cell) }
            }
        } else {
            cell.display(context: context, peer: nil, name: tr("Вы", "You"), text: pendingText ?? "", own: true, russian: russian, value: nil)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if more, !loading, !posting, !retryPage, indexPath.row >= rows.count - 4, let last = rows.last {
            load(before: last.id.id)
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !posting, let message = row(at: indexPath), message.author?.id == context.account.peerId,
              let root, message.id.peerId == root.peerId, message.id != root else { return nil }
        let action = UIContextualAction(style: .destructive, title: tr("Удалить", "Delete")) { [weak self] _, _, done in
            guard let self, !self.posting, self.rows.contains(where: { $0.id == message.id }) else { done(false); return }
            if self.replyTarget == message.id { self.cancelReply() }
            self.deleted.insert(message.id)
            self.rows.removeAll(where: { $0.id == message.id })
            self.total = max(0, self.total - 1)
            self.updatedCount?(self.total)
            done(true)
            self.table.reloadData()
            if self.rows.isEmpty && self.pendingText == nil { self.show(self.tr("Комментариев пока нет", "No comments yet")) }
            let _ = self.context.engine.messages.deleteMessagesInteractively(messageIds: [message.id], type: .forEveryone).start()
        }
        let config = UISwipeActionsConfiguration(actions: [action])
        config.performsFirstActionWithFullSwipe = false
        return config
    }
}

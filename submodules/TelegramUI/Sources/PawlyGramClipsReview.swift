import UIKit
import TelegramCore
import SwiftSignalKit
import AccountContext

struct PGReviewCard {
    let source: EngineMessage
    let number: Int
    let version: Int
    let link: URL
    let suggested: [UInt16]

    var batch = false
    var approved = false
    struct Key: Hashable {
        let message: EngineMessage.Id
        let number: Int
        let version: Int
    }
    var key: Key { Key(message: source.id, number: number, version: version) }

    private init(_ source: EngineMessage, entry: PGSubmission) {
        self.source = source
        number = entry.number
        version = entry.version
        link = entry.link
        suggested = entry.topics
        approved = entry.approved
        batch = true
    }

    static func submissions(_ message: EngineMessage, opened: URL) -> [PGReviewCard]? {
        guard message.id.peerId.namespace == Namespaces.Peer.CloudUser,
              message.id.peerId.id._internalGetInt64Value() == 9011045578,
              message.author?.id == message.id.peerId,
              message.forwardInfo == nil, message.id.namespace == Namespaces.Message.Cloud,
              let rows = PGSubmission.parse(message.text, opened: opened) else { return nil }
        return rows.map { PGReviewCard(message, entry: $0) }
    }

    init?(_ message: EngineMessage) {
        guard message.id.peerId.namespace == Namespaces.Peer.CloudUser,
              message.id.peerId.id._internalGetInt64Value() == 9011045578,
              message.author?.id == message.id.peerId,
              message.forwardInfo == nil, message.id.namespace == Namespaces.Message.Cloud else { return nil }
        let lines = message.text.components(separatedBy: "\n")
        guard lines.count >= 4, let title = lines.first else { return nil }
        let fields = title.components(separatedBy: " · ")
        guard (3...4).contains(fields.count), fields[0].hasPrefix("№"), fields[1] == "review",
              let number = Int(fields[0].dropFirst()), number > 0,
              let url = PawlyGramClip.postURL(lines[1]), PawlyGramClip.isPostPath(url.path) else { return nil }
        if fields.count == 4 {
            guard fields[3].first == "v", let n = Int(fields[3].dropFirst()), n > 0 else { return nil }
            version = n
        } else { version = 1 }
        self.number = number
        self.source = message
        self.link = url
        let text = lines.last(where: { $0.hasPrefix("Темы — ") }) ?? ""
        let parts = String(text.dropFirst(7)).components(separatedBy: ", ")
        suggested = parts.compactMap { part in
            guard let token = part.split(separator: " ").first else { return nil }
            return UInt16(token)
        }
    }
}

// Reuse a verified account for the process lifetime, including another Clips controller.
// A sponsor badge is public and deliberately has no bearing on permissions.
final class PGEditorSession {
    private let bot = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: EnginePeer.Id.Id._internalFromInt64Value(9011045578))
    private let probe = MetaDisposable()
    private let request = MetaDisposable()
    private var active: String?
    private static var accounts = Set<EnginePeer.Id>()
    private var lastProbe: Date = .distantPast
    private(set) var admin = false
    var log: ((String) -> Void)?
    deinit { probe.dispose(); request.dispose() }

    func remember(_ card: PGReviewCard, account: EnginePeer.Id) {
        guard card.source.id.peerId == bot else { return }
        Self.accounts.insert(account)
        admin = true
    }
    func detect(_ context: AccountContext, changed: @escaping () -> Void) {
        guard !admin else { return }
        let account = context.account.peerId
        if Self.accounts.contains(account) {
            admin = true
            changed()
            return
        }
        guard Date().timeIntervalSince(lastProbe) > 3 else { return }
        lastProbe = Date()
        probe.set((context.engine.data.get(TelegramEngine.EngineData.Item.Messages.ChatListIndex(id: bot))
        |> take(1) |> deliverOnMainQueue).start(next: { [weak self] index in
            guard let self, index != nil else { return }
            self.probe.set((context.engine.messages.clipHistory(peer: self.bot) |> take(1) |> deliverOnMainQueue).start(next: { [weak self] recent in
                guard let self else { return }
                if recent.contains(where: { self.authentic($0) && (PGReviewCard($0) != nil ||
                    ($0.text.hasPrefix("Публикация — ") && $0.text.contains("\nИндекс ")) ||
                    $0.text.hasPrefix("PawlyGram · редактор\n") || $0.text == "Заявок на проверку больше нет.") }) {
                    Self.accounts.insert(account)
                    self.admin = true
                    changed()
                }
            }))
        }))
    }
    private func authentic(_ message: EngineMessage) -> Bool {
        message.id.peerId == bot && message.author?.id == bot && message.forwardInfo == nil && message.id.namespace == Namespaces.Message.Cloud
    }
    func send(_ body: String, reply: EngineMessage.Id?, context: AccountContext, completion: @escaping (String?) -> Void) {
        guard admin, Self.accounts.contains(context.account.peerId), active == nil else { completion(nil); return }
        let nonce = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
        active = nonce
        let finish: (String?) -> Void = { [weak self] value in
            guard let self, self.active == nonce else { return }
            self.active = nil
            self.request.set(nil)
            self.log?(value == nil ? "Модерация · нет ответа" : value == "error" ? "Модерация · команда отклонена" : "Модерация · получено подтверждение")
            completion(value)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 22) { finish(nil) }
        let signal = context.engine.messages.sendClipEditorCommand(to: bot, reply: reply, text: "/pg \(nonce) \(body)")
        request.set((signal |> deliverOnMainQueue).start(next: { [weak self] status in
            guard let self, self.active == nonce, case .done = status else { return }
            self.poll(context, nonce: nonce, attempt: 0, finish: finish)
        }, error: { _ in finish(nil) }))
    }
    private func poll(_ context: AccountContext, nonce: String, attempt: Int, finish: @escaping (String?) -> Void) {
        let delay = [0.45, 0.8, 1.4, 2.0, 3.0, 4.0][attempt]
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.active == nonce else { return }
            self.request.set((context.engine.messages.clipHistory(peer: self.bot) |> take(1) |> deliverOnMainQueue).start(next: { [weak self] recent in
                guard let self, self.active == nonce else { return }
                let prefix = "PGOK:\(nonce):"
                if let receipt = recent.first(where: { self.authentic($0) && $0.text.hasPrefix(prefix) }) {
                    finish(String(receipt.text.dropFirst(prefix.count)))
                } else if attempt < 5 {
                    self.poll(context, nonce: nonce, attempt: attempt + 1, finish: finish)
                } else { finish(nil) }
            }))
        }
    }
}

final class PGReviewBar: PGReviewControls {
    private var ru = false
    private var edits = [PGReviewCard.Key: [UInt16]]()
    private var handled = Set<PGReviewCard.Key>()
    let editor = PGEditorSession()
    private let nextCard = MetaDisposable()
    private var waiting: PGReviewCard.Key?
    private var card: PGReviewCard?
    var pick: ((PGTopicPicker) -> Void)?
    var done: ((PGReviewCard, PGReviewCard?) -> Void)?
    var notice: ((String) -> Void)?
    var context: AccountContext?

    override init(material: UIBlurEffect.Style) {
        super.init(material: material)
        onTopics = { [weak self] in self?.selectTopics() }
        onDecision = { [weak self] decision in self?.send(decision) }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { nextCard.dispose() }
    private func labels(_ card: PGReviewCard) -> [UInt16] {
        let names = PGTopics.shared?.names ?? [:]
        return Array((edits[card.key] ?? card.suggested).filter { names[$0] != nil }.prefix(8))
    }
    func update(_ card: PGReviewCard?, russian: Bool, hidden: Bool) {
        self.card = card
        ru = russian
        guard let card, !hidden else { isHidden = true; return }
        isHidden = false
        if let context { editor.remember(card, account: context.account.peerId) }
        let selected = labels(card)
        var topic = selected.first.flatMap { PGTopics.shared?.names[$0] } ?? (ru ? "Выбрать темы" : "Select topics")
        if selected.count > 1 { topic += " +\(selected.count - 1)" }
        showReview(topic: topic, finished: handled.contains(card.key), busy: waiting != nil, russian: ru)
    }
    private func selectTopics() {
        guard let card, let topics = PGTopics.shared else { return }
        pick?(PGTopicPicker(topics: topics, selected: labels(card), russian: ru) { [weak self] selected in
            guard let self, self.card?.key == card.key else { return }
            self.edits[card.key] = selected
            self.update(card, russian: self.ru, hidden: self.isHidden)
        })
    }
    private func send(_ action: PGReviewDecision) {
        guard let card, let context, waiting == nil else { return }
        if card.batch && action == .skip { complete(card, nil); return }
        let selected = action == .approve ? labels(card) : []
        if action == .approve, selected.isEmpty { selectTopics(); return }
        let labelsText = selected.isEmpty ? "-" : selected.map { String($0) }.joined(separator: ",")
        waiting = card.key
        update(card, russian: ru, hidden: false)
        editor.send("\(action.rawValue) \(card.number) \(card.version) \(labelsText)", reply: card.source.id, context: context) { [weak self] result in
            guard let self else { return }
            if card.batch {
                guard result == "saved" else {
                    self.failed(result == "error" ? (self.ru ? "Заявка изменилась. Обновите /submissions" : "Refresh /submissions") : nil)
                    return
                }
                self.handled.insert(card.key)
                self.complete(card, nil)
                return
            }
            guard let result, let number = Int(result), number >= 0 else {
                self.failed(result == "error" ? (self.ru ? "Карточка устарела или изменились темы. Откройте /review" : "Check the latest card in /review") : nil)
                return
            }
            if action != .skip { self.handled.insert(card.key) }
            guard number > 0 else { self.complete(card, nil); return }
            self.find(number, after: card, attempt: 0)
        }
    }
    private func failed(_ text: String?) {
        waiting = nil
        update(card, russian: ru, hidden: isHidden)
        notice?(text ?? (ru ? "Нет подтверждения. Проверьте /review" : "No confirmation. Check /review"))
    }
    private func complete(_ from: PGReviewCard, _ next: PGReviewCard?) {
        waiting = nil
        update(card, russian: ru, hidden: isHidden)
        if card?.key == from.key && !isHidden { done?(from, next) }
    }
    private func find(_ number: Int, after source: PGReviewCard, attempt: Int) {
        guard let context else { failed(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + [0.55, 1.0, 2.0, 3.0][attempt]) { [weak self] in
            guard let self, self.waiting == source.key else { return }
            let peer = source.source.id.peerId
            self.nextCard.set((context.engine.messages.clipHistory(peer: peer)
            |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self else { return }
                if let found = result.compactMap({ PGReviewCard($0) }).first(where: { $0.number == number && $0.source.id.id > source.source.id.id }) {
                    self.complete(source, found)
                } else if attempt < 3 { self.find(number, after: source, attempt: attempt + 1) }
                else { self.failed(self.ru ? "Решение принято. Следующая карточка в боте" : "Decision saved. Check the bot for the next card") }
            }))
        }
    }
}

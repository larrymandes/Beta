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

final class PGTopicPicker: UITableViewController, UISearchResultsUpdating {
    private let topics: PGTopics
    private var ids: [UInt16]
    private var chosen: [UInt16]
    private let search = UISearchController(searchResultsController: nil)
    private let save: ([UInt16]) -> Void
    private let ru: Bool

    init(topics: PGTopics, selected: [UInt16], russian: Bool, save: @escaping ([UInt16]) -> Void) {
        self.topics = topics
        chosen = selected.filter { topics.names[$0] != nil }
        self.save = save
        self.ru = russian
        ids = topics.search("")
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = ru ? "Название или ключевое слово" : "Name or keyword"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(apply))
        updateSearchResults(for: search)
    }
    @objc private func close() { navigationController?.dismiss(animated: true) }
    @objc private func apply() { save(chosen); close() }
    func updateSearchResults(for searchController: UISearchController) {
        title = (ru ? "Темы" : "Topics") + " · \(chosen.count)/8"
        ids = topics.search(searchController.searchBar.text ?? "")
        ids = ids.filter { chosen.contains($0) } + ids.filter { !chosen.contains($0) }
        tableView.reloadData()
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { ids.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "tag") ?? UITableViewCell(style: .default, reuseIdentifier: "tag")
        let key = ids[indexPath.row]
        cell.textLabel?.text = topics.names[key]
        cell.textLabel?.numberOfLines = 0
        cell.accessoryType = chosen.contains(key) ? .checkmark : .none
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let id = ids[indexPath.row]
        tableView.deselectRow(at: indexPath, animated: true)
        if let n = chosen.firstIndex(of: id) { chosen.remove(at: n) }
        else if chosen.count < 8 { chosen.append(id) }
        else { UINotificationFeedbackGenerator().notificationOccurred(.warning); return }
        title = (ru ? "Темы" : "Topics") + " · \(chosen.count)/8"
        tableView.reloadRows(at: [indexPath], with: .none)
    }
}

final class PGReviewBar: UIVisualEffectView {
    private let row = UIStackView()
    private let topics = UIButton(type: .system)
    private let approve = UIButton(type: .system)
    private let reject = UIButton(type: .system)
    private let skip = UIButton(type: .system)
    private var ru = false
    private var edits = [EngineMessage.Id: [UInt16]]()
    private var handled = Set<EngineMessage.Id>()
    private let callback = MetaDisposable()
    private let nextCard = MetaDisposable()
    private var waiting: EngineMessage.Id?
    private var card: PGReviewCard?
    var pick: ((PGTopicPicker) -> Void)?
    var done: ((PGReviewCard, PGReviewCard?) -> Void)?
    var notice: ((String) -> Void)?
    var context: AccountContext?

    init(material: UIBlurEffect.Style) {
        super.init(effect: UIBlurEffect(style: material))
        layer.cornerRadius = 21
        clipsToBounds = true
        isHidden = true
        row.alignment = .fill
        row.spacing = 4
        contentView.addSubview(row)
        for button in [reject, topics, approve, skip] {
            button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.layer.cornerRadius = 17
            button.clipsToBounds = true
            row.addArrangedSubview(button)
        }
        reject.tintColor = .systemRed
        reject.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        approve.backgroundColor = .systemBlue
        approve.tintColor = .white
        skip.tintColor = .white
        skip.setImage(UIImage(systemName: "forward.end.fill"), for: .normal)
        topics.tintColor = .white
        topics.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reject.widthAnchor.constraint(equalToConstant: 40).isActive = true
        skip.widthAnchor.constraint(equalToConstant: 40).isActive = true
        approve.widthAnchor.constraint(equalToConstant: 94).isActive = true
        topics.addTarget(self, action: #selector(selectTopics), for: .touchUpInside)
        approve.addTarget(self, action: #selector(accept), for: .touchUpInside)
        reject.addTarget(self, action: #selector(decline), for: .touchUpInside)
        skip.addTarget(self, action: #selector(next), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { callback.dispose(); nextCard.dispose() }
    override func layoutSubviews() {
        super.layoutSubviews()
        row.frame = bounds.insetBy(dx: 5, dy: 4)
    }
    private func labels(_ card: PGReviewCard) -> [UInt16] {
        let names = PGTopics.shared?.names ?? [:]
        return Array((edits[card.source.id] ?? card.suggested).filter { names[$0] != nil }.prefix(8))
    }
    func update(_ card: PGReviewCard?, russian: Bool, hidden: Bool) {
        self.card = card
        ru = russian
        guard let card, !hidden else { isHidden = true; return }
        isHidden = false
        let selected = labels(card)
        var topic = selected.first.flatMap { PGTopics.shared?.names[$0] } ?? (ru ? "Выбрать темы" : "Select topics")
        if selected.count > 1 { topic += " +\(selected.count - 1)" }
        topics.setTitle(topic, for: .normal)
        let finished = handled.contains(card.source.id)
        topics.isEnabled = !finished
        approve.isEnabled = !finished
        reject.isEnabled = !finished
        approve.setTitle(finished ? (ru ? "Готово" : "Done") : (ru ? "Одобрить" : "Approve"), for: .normal)
        reject.accessibilityLabel = ru ? "Отклонить" : "Reject"
        skip.accessibilityLabel = ru ? "Далее без решения" : "Skip without deciding"
        row.isUserInteractionEnabled = waiting == nil
        row.alpha = waiting == nil ? 1 : 0.45
    }
    @objc private func selectTopics() {
        guard let card, let topics = PGTopics.shared else { return }
        pick?(PGTopicPicker(topics: topics, selected: labels(card), russian: ru) { [weak self] selected in
            guard let self, self.card?.source.id == card.source.id else { return }
            self.edits[card.source.id] = selected
            self.update(card, russian: self.ru, hidden: self.isHidden)
        })
    }
    @objc private func accept() { send("a") }
    @objc private func decline() { send("r") }
    @objc private func next() { send("n") }
    private func send(_ action: String) {
        guard let card, let context, waiting == nil else { return }
        let selected = action == "a" ? labels(card) : []
        if action == "a", selected.isEmpty { selectTopics(); return }
        let raw = "pg:\(action):\(card.number):\(card.version):" + selected.map { String($0) }.joined(separator: ",")
        guard raw.utf8.count <= 64 else { notice?(ru ? "Выберите меньше тем" : "Select fewer topics"); return }
        waiting = card.source.id
        update(card, russian: ru, hidden: false)
        let request = context.engine.messages.requestMessageActionCallback(messageId: card.source.id, isGame: false, password: nil, data: EngineMemoryBuffer(data: Data(raw.utf8)))
        callback.set((request |> take(1) |> deliverOnMainQueue).start(next: { [weak self] result in
            guard let self else { return }
            guard case let .toast(text) = result, text.hasPrefix("PGOK:\(card.number):"),
                  let number = Int(text.split(separator: ":").last ?? "") else {
                if case let .alert(text) = result { self.failed(text) } else { self.failed(nil) }
                return
            }
            if action != "n" { self.handled.insert(card.source.id) }
            guard number > 0 else { self.complete(card, nil); return }
            self.find(number, after: card, attempt: 0)
        }, error: { [weak self] _ in self?.failed(nil) }))
    }
    private func failed(_ text: String?) {
        waiting = nil
        update(card, russian: ru, hidden: isHidden)
        notice?(text ?? (ru ? "Нет подтверждения. Проверьте /review" : "No confirmation. Check /review"))
    }
    private func complete(_ from: PGReviewCard, _ next: PGReviewCard?) {
        waiting = nil
        update(card, russian: ru, hidden: isHidden)
        if card?.source.id == from.source.id && !isHidden { done?(from, next) }
    }
    private func find(_ number: Int, after source: PGReviewCard, attempt: Int) {
        guard let context else { failed(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + [0.55, 1.0, 2.0, 3.0][attempt]) { [weak self] in
            guard let self, self.waiting == source.source.id else { return }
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

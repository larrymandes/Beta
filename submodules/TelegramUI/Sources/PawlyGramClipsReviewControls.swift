import UIKit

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

// UIKit-only so the iPhone SDK can check the actual controls before Bazel
// builds TelegramCore. UIAction avoids collisions with UIResponder selectors.
enum PGReviewDecision: String {
    case approve = "a"
    case reject = "r"
    case skip = "n"
}

class PGReviewControls: UIVisualEffectView {
    var onTopics: (() -> Void)?
    var onDecision: ((PGReviewDecision) -> Void)?

    private let row = UIStackView()
    private let topics = UIButton(type: .system)
    private let approve = UIButton(type: .system)
    private let reject = UIButton(type: .system)
    private let skip = UIButton(type: .system)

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
        topics.addAction(UIAction { [weak self] _ in self?.onTopics?() }, for: .touchUpInside)
        approve.addAction(UIAction { [weak self] _ in self?.onDecision?(.approve) }, for: .touchUpInside)
        reject.addAction(UIAction { [weak self] _ in self?.onDecision?(.reject) }, for: .touchUpInside)
        skip.addAction(UIAction { [weak self] _ in self?.onDecision?(.skip) }, for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() {
        super.layoutSubviews()
        row.frame = bounds.insetBy(dx: 5, dy: 4)
    }

    func showReview(topic: String, finished: Bool, busy: Bool, russian ru: Bool) {
        topics.setTitle(topic, for: .normal)
        topics.isEnabled = !finished
        approve.isEnabled = !finished
        reject.isEnabled = !finished
        approve.setTitle(finished ? (ru ? "Готово" : "Done") : (ru ? "Одобрить" : "Approve"), for: .normal)
        reject.accessibilityLabel = ru ? "Отклонить" : "Reject"
        skip.accessibilityLabel = ru ? "Далее без решения" : "Skip without deciding"
        row.isUserInteractionEnabled = !busy
        row.alpha = !busy ? 1 : 0.45
    }
}

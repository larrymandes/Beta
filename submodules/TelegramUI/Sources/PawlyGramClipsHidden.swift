import UIKit

// The editor keeps a stable snapshot while the user searches. Selection is by
// catalog ID, so a filter change cannot remove or hide an adjacent row.
final class PGHiddenScreen: UITableViewController, UISearchResultsUpdating {
    private let creators: Bool
    private let names: [UInt64: String]
    private let ordered: [UInt64]
    private var hidden: Set<UInt64>
    private let ru: Bool
    private let update: ([UInt64: String], Bool) -> Void
    private let search = UISearchController(searchResultsController: nil)
    private var visible = [UInt64]()
    private var selected = Set<UInt64>()
    private var adding = false
    private var query = ""
    private var showsAdd: Bool { !adding && query.isEmpty }

    init(creators: Bool, names: [UInt64: String], hidden: Set<UInt64>, russian: Bool, update: @escaping ([UInt64: String], Bool) -> Void) {
        self.creators = creators
        self.names = names
        self.hidden = hidden
        self.ru = russian
        self.update = update
        self.ordered = names.keys.sorted { a, b in
            let comparison = (names[a] ?? "").localizedStandardCompare(names[b] ?? "")
            return comparison == .orderedSame ? a < b : comparison == .orderedAscending
        }
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.rowHeight = 52
        tableView.keyboardDismissMode = .onDrag
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "entry")
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        search.searchBar.placeholder = creators ? tr("Найти автора", "Search creators") : tr("Найти тему", "Search topics")
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        showList(adding: false)
    }

    private func tr(_ russian: String, _ english: String) -> String { ru ? russian : english }

    private func showList(adding: Bool) {
        search.isActive = false
        search.searchBar.text = nil
        self.adding = adding
        selected.removeAll()
        if adding {
            title = creators ? tr("Выберите авторов", "Choose creators") : tr("Выберите темы", "Choose topics")
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: tr("Скрыть", "Hide"), style: .done, target: self, action: #selector(save))
            updateSelection()
        } else {
            title = creators ? tr("Скрытые авторы", "Hidden creators") : tr("Скрытые темы", "Hidden topics")
            navigationItem.leftBarButtonItem = nil
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        }
        refresh()
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    }

    private func updateSelection() {
        isModalInPresentation = !selected.isEmpty
        navigationItem.rightBarButtonItem?.isEnabled = !selected.isEmpty
        let count = selected.isEmpty ? "" : " (\(selected.count))"
        navigationItem.rightBarButtonItem?.title = tr("Скрыть", "Hide") + count
    }

    @objc private func close() { dismiss(animated: true) }
    @objc private func cancel() {
        isModalInPresentation = false
        showList(adding: false)
    }
    @objc private func save() {
        guard adding, !selected.isEmpty else { return }
        apply(selected, hide: true)
        cancel()
    }

    private func apply(_ ids: Set<UInt64>, hide: Bool) {
        let changes = names.filter { ids.contains($0.key) }
        guard !changes.isEmpty else { return }
        if hide { hidden.formUnion(changes.keys) }
        else { hidden.subtract(changes.keys) }
        update(changes, hide)
    }

    private func label(_ id: UInt64) -> String {
        let name = names[id] ?? String(id)
        return creators ? "@" + name : name
    }

    private func refresh() {
        let text = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        query = text
        visible = ordered.filter { id in
            hidden.contains(id) != adding && (text.isEmpty || label(id).localizedStandardContains(text))
        }
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) { refresh() }

    override func numberOfSections(in tableView: UITableView) -> Int {
        showsAdd && !hidden.isEmpty ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? visible.count + (showsAdd ? 1 : 0) : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        if adding && creators { return tr("Из ленты и истории", "From your feed and history") }
        if adding { return tr("Темы", "Topics") }
        if !query.isEmpty { return tr("Найдено", "Results") + " · \(visible.count)" }
        return tr("Исключения", "Exceptions") + " · \(hidden.count)"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        if !query.isEmpty && visible.isEmpty { return tr("Ничего не найдено", "No matches") }
        if adding {
            if visible.isEmpty {
                return creators
                    ? tr("Других авторов пока нет. Автора также можно скрыть в меню «…» на клипе в «Для вас».", "No more creators here. You can also hide a creator from the … menu on a For You clip.")
                    : tr("Нет других тем для выбора.", "No more topics to choose from.")
            }
            return tr("Можно выбрать несколько. Изменения появятся при обновлении ленты.", "Select one or more. Changes apply when the feed refreshes.")
        }
        if hidden.isEmpty {
            return creators ? tr("Вы пока не скрыли ни одного автора.", "No hidden creators yet.") : tr("Вы пока не скрыли ни одной темы.", "No hidden topics yet.")
        }
        return tr("Чтобы вернуть клипы в рекомендации, смахните строку влево.", "Swipe left to include these clips in recommendations again.")
    }

    private func entry(at path: IndexPath) -> UInt64? {
        let index = path.row - (showsAdd ? 1 : 0)
        return path.section == 0 && visible.indices.contains(index) ? visible[index] : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "entry", for: indexPath)
        var content = UIListContentConfiguration.cell()
        cell.accessoryType = .none
        cell.accessibilityTraits = .button
        if let id = entry(at: indexPath) {
            content.text = label(id)
            content.textProperties.numberOfLines = 1
            content.image = UIImage(systemName: creators ? "person.crop.circle.fill" : "number.circle.fill")
            content.imageProperties.tintColor = creators ? .systemBlue : .systemIndigo
            content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28)
            if adding && selected.contains(id) {
                cell.accessoryType = .checkmark
                cell.accessibilityTraits.insert(.selected)
            }
        } else if indexPath.section == 0 {
            content.text = creators ? tr("Добавить авторов", "Add creators") : tr("Добавить темы", "Add topics")
            content.image = UIImage(systemName: "plus")
            content.imageProperties.tintColor = .systemBlue
            content.textProperties.color = .systemBlue
        } else {
            content.text = creators ? tr("Вернуть всех авторов", "Unhide all creators") : tr("Вернуть все темы", "Unhide all topics")
            content.textProperties.alignment = .center
            content.textProperties.color = .systemRed
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let id = entry(at: indexPath) else {
            if indexPath.section == 0 { showList(adding: true) }
            else { confirmRestore(hidden) }
            return
        }
        if adding {
            if !selected.insert(id).inserted { selected.remove(id) }
            updateSelection()
            tableView.reloadRows(at: [indexPath], with: .none)
        } else {
            confirmRestore([id])
        }
    }

    private func confirmRestore(_ ids: Set<UInt64>) {
        let name = ids.count == 1 ? ids.first.map { label($0) } : nil
        let title = name ?? (creators ? tr("Вернуть всех авторов?", "Unhide all creators?") : tr("Вернуть все темы?", "Unhide all topics?"))
        let message = tr("Клипы снова смогут появляться в «Для вас».", "These clips can appear in For You again.")
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: tr("Отмена", "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: tr("Вернуть", "Unhide"), style: .default) { [weak self] _ in
            self?.apply(ids, hide: false)
            self?.refresh()
        })
        let presenter: UIViewController = search.isActive ? search : self
        presenter.present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        !adding && entry(at: indexPath) != nil
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard !adding, let id = entry(at: indexPath) else { return nil }
        let restore = UIContextualAction(style: .normal, title: tr("Вернуть", "Unhide")) { [weak self] _, _, done in
            guard let self, self.hidden.contains(id) else { done(false); return }
            self.apply([id], hide: false)
            done(true)
            self.refresh()
        }
        restore.backgroundColor = .systemBlue
        return UISwipeActionsConfiguration(actions: [restore])
    }
}

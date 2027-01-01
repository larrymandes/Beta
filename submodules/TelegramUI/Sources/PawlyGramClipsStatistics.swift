import Foundation
import UIKit

protocol PGStatisticsModel: AnyObject {
    var publishedVersion: PGControl? { get }
    func statistics(_ completion: @escaping (PGStatistics) -> Void)
    func adjust(_ tag: UInt16, by delta: Double)
    func toggle(topic: UInt16)
}

struct PGStatistics {
    struct Count {
        var seen = 0
        var photos = 0
        var albums = 0
        var skipped = 0
        var finished = 0
        var likes = 0
        var comments = 0
        var shares = 0
        var positive = 0
        var negative = 0

        mutating func add(_ event: PGHistory.Event, photo: Bool) {
            if event.seen {
                let views = 1 + (event.earlierViews ?? 0)
                seen += views
                if photo { photos += views }
                if (event.totalSlides ?? 0) > 1 { albums += views }
                skipped += event.earlierSkips ?? 0
                finished += event.earlierFinishes ?? 0
                if event.watched < 0 { skipped += 1 }
                if event.watched >= 3 { finished += 1 }
            }
            if event.liked { likes += 1 }
            if event.commented { comments += 1 }
            if event.shared { shares += 1 }
            if event.mark > 0 { positive += 1 }
            if event.mark < 0 { negative += 1 }
        }

        func lines(_ ru: Bool) -> [(String, String)] {
            let labels = ru ? ["Просмотрено", "Из них с фото", "Карусели", "Досмотры", "Быстрые пропуски", "Лайки", "С комментариями", "Отправлено", "Интересно", "Неинтересно"]
                            : ["Viewed", "Photo posts", "Carousels", "Completed", "Skipped early", "Likes", "Commented", "Shared", "Interesting", "Not interested"]
            let values = [seen, photos, albums, finished, skipped, likes, comments, shares, positive, negative]
            return zip(labels, values).map { ($0.0, String($0.1)) }
        }
    }
    struct Topic {
        let id: UInt16
        let name: String
        let learned: Double
        let recent: Double
        let imported: Double
        let count: Count
        var manual: Double
        var hidden: Bool
        var total: Double { learned + imported + manual }
        static func score(_ x: Double) -> String { abs(x) < 0.005 ? "0" : String(format: "%+.2f", x) }
    }
    var all = Count()
    var topics: [Topic] = []

    init(_ state: PGHistory, ranker: PGRanker?) {
        let now = Date().timeIntervalSince1970
        let names = PGTopics.shared?.names ?? [:]
        let labels = names.map { PGSnapshot.Tag(id: $0.key, name: $0.value, kind: "", parents: [], needs: [], tier: 2) }
        let model = ranker ?? PGRanker(PGSnapshot(revision: 0, source: PGChannels.source, tags: labels, rows: [], byTikTokId: [:],
                                                  byteCount: 0, fileDigest: "", latestDay: 0))
        let profile = model.learn(state, now: now)
        let decay = pow(2.0, -max(0, now - state.importedAt) / (42 * 86400))
        var counts = [UInt16: Count]()
        for (id, event) in state.events {
            let i = model.snapshot.byTikTokId[id]
            let photo = i.map { model.snapshot.rows[$0].photo } ?? event.photo ?? false
            all.add(event, photo: photo)
            let weights = model.weights(id) ?? event.features ?? [:]
            for key in weights.keys { counts[key, default: Count()].add(event, photo: photo) }
        }
        for (key, name) in names {
            let seed = (state.imported.topics[String(key)] ?? 0) * decay
            let manual = state.adjustments?[key] ?? 0
            let learned = (profile.long[key] ?? 0) - seed - manual
            topics.append(Topic(id: key, name: name, learned: learned, recent: profile.recent[key] ?? 0,
                                imported: seed, count: counts[key] ?? Count(), manual: manual, hidden: state.hiddenTags.contains(key)))
        }
        topics.sort { a, b in
            if a.total != b.total { return a.total > b.total }
            if a.count.seen != b.count.seen { return a.count.seen > b.count.seen }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

final class PGStatsScreen: UITableViewController, UISearchResultsUpdating {
    private let model: PGStatisticsModel
    private let ru: Bool
    var browse: ((UInt16, String) -> Void)?
    var drawChart: ((UIView, [(String, Double, UIColor)]) -> Void)?
    private let chart = UIView()
    private let chartTitle = UILabel()
    private let center = UILabel()
    private let chartLegend = UILabel()
    private let mode = UISegmentedControl()
    private let header = UIView()
    private var colors = [UInt16: UIColor]()
    private let search = UISearchController(searchResultsController: nil)
    private var stats: PGStatistics?
    private var topics = [PGStatistics.Topic]()
    private var overview = [(String, String)]()
    private var filtering: Bool { !(search.searchBar.text ?? "").isEmpty }

    init(model: PGStatisticsModel, russian: Bool) {
        self.model = model
        ru = russian
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = ru ? "Мои интересы" : "My interests"
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = ru ? "Найти тему" : "Search topics"
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        definesPresentationContext = true
        let segmentTitles: [String] = ru ? ["Интересы", "Недавние", "Снижение"] : ["Interests", "Recent", "Reduced"]
        for index in segmentTitles.indices {
            mode.insertSegment(withTitle: segmentTitles[index], at: index, animated: false)
        }
        mode.selectedSegmentIndex = 0
        mode.addTarget(self, action: #selector(changeMode), for: .valueChanged)
        header.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 335)
        for label in [center, chartTitle, chartLegend] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.8
        }
        center.font = .systemFont(ofSize: 24, weight: .semibold)
        chartTitle.font = .systemFont(ofSize: 21, weight: .semibold)
        chartLegend.font = .systemFont(ofSize: 14)
        chartLegend.textColor = .secondaryLabel
        chartLegend.numberOfLines = 2
        header.addSubview(chart)
        header.addSubview(center)
        header.addSubview(chartTitle)
        header.addSubview(chartLegend)
        header.addSubview(mode)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = header.bounds.width
        chart.frame = CGRect(x: floor((w - 240) / 2), y: 6, width: 240, height: 200)
        center.frame = CGRect(x: (w - 92) / 2, y: 88, width: 92, height: 36)
        chartTitle.frame = CGRect(x: 14, y: 213, width: w - 28, height: 26)
        chartLegend.frame = CGRect(x: 24, y: 243, width: w - 48, height: 39)
        mode.frame = CGRect(x: 24, y: 294, width: w - 48, height: 35)
    }

    private func weight(_ item: PGStatistics.Topic) -> Double {
        if item.hidden { return 0 }
        switch mode.selectedSegmentIndex {
        case 1: return max(0, item.recent)
        case 2: return max(0, -item.total)
        default: return max(0, item.total)
        }
    }

    @objc private func changeMode() { updateSearchResults(for: search) }

    private func refreshChart() {
        guard !filtering, let drawChart, stats != nil else {
            if tableView.tableHeaderView != nil { tableView.tableHeaderView = nil }
            return
        }
        let active = topics.filter { weight($0) > 0 }
        let palette: [UIColor] = [.systemBlue, .systemTeal, .systemOrange, .systemIndigo, .systemPink, .systemGreen]
        var slices: [(String, Double, UIColor)] = []
        colors.removeAll()
        for (i, topic) in active.prefix(5).enumerated() {
            slices.append((topic.name, weight(topic), palette[i]))
            colors[topic.id] = palette[i]
        }
        if active.count > 5 {
            slices.append((ru ? "Другие" : "Other", active.dropFirst(5).reduce(0.0) { $0 + weight($1) }, palette[5]))
        }
        chartTitle.text = mode.selectedSegmentIndex == 2 ? (ru ? "Реже в ленте" : "Less in your feed") : (ru ? "Влияние тем" : "Topic influence")
        chartLegend.text = active.isEmpty ? (ru ? "Пока нет оценок. Выберите тему ниже, чтобы изменить её вес." : "No scores yet. Select a topic below to adjust it.") :
            (ru ? "В центре — число тем. Нажмите на сектор, чтобы увидеть его долю и баллы." : "Topic count in the centre. Tap a slice for its share and score.")
        center.text = active.isEmpty ? "—" : String(active.count)
        chart.isHidden = active.isEmpty
        if !active.isEmpty { drawChart(chart, slices) }
        if tableView.tableHeaderView == nil { tableView.tableHeaderView = header }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.statistics { [weak self] value in
            guard let self else { return }
            self.stats = value
            self.overview = value.all.lines(self.ru)
            let app = Bundle.main
            let build = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
            let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            self.overview.append(("PawlyGram", "\(version) (\(build))"))
            if let header = self.model.publishedVersion, header.build > 0 {
                let older = Int(build).map { $0 < header.build } ?? false
                let label = older ? (self.ru ? "Доступно обновление" : "Update available") : (self.ru ? "Версия в каталоге" : "Catalog version")
                self.overview.append((label, "\(header.version) (\(header.build))"))
            }
            self.updateSearchResults(for: self.search)
        }
    }
    @objc private func close() { dismiss(animated: true) }

    func updateSearchResults(for searchController: UISearchController) {
        let query = searchController.searchBar.text ?? ""
        let keys = query.isEmpty ? Set<UInt16>() : Set(PGTopics.shared?.search(query) ?? [])
        topics = (stats?.topics ?? []).filter { query.isEmpty || keys.contains($0.id) }.sorted { weight($0) > weight($1) }
        refreshChart()
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? (filtering ? 0 : overview.count) : topics.count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 { return filtering ? nil : (ru ? "Для вас · на устройстве" : "For You · on this device") }
        return (ru ? "Темы · " : "Topics · ") + String(topics.count)
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0, !filtering else { return nil }
        return ru ? "Считаем клипы, а не повторные нажатия. Один клип может относиться к нескольким темам. Выберите тему, чтобы изменить её вес." : "Counts unique clips. Each can have several topics. Select a topic to adjust its weight."
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        if indexPath.section == 0 {
            let row = overview[indexPath.row]
            let icons = ["play.rectangle", "photo", "square.stack", "checkmark.circle", "forward.end", "heart", "bubble.left", "paperplane", "hand.thumbsup", "hand.thumbsdown", "app", "arrow.down.circle"]
            if indexPath.row < icons.count {
                cell.imageView?.image = UIImage(systemName: icons[indexPath.row])
                cell.imageView?.tintColor = [UIColor.systemBlue, .systemTeal, .systemIndigo, .systemGreen, .systemOrange, .systemPink][indexPath.row % 6]
            }
            cell.textLabel?.text = row.0
            cell.detailTextLabel?.text = row.1
            cell.selectionStyle = .none
        } else {
            let t = topics[indexPath.row]
            cell.textLabel?.text = t.name
            if let color = colors[t.id], !filtering {
                cell.imageView?.image = UIImage(systemName: "circle.fill")
                cell.imageView?.tintColor = color
            }
            cell.textLabel?.numberOfLines = 0
            cell.detailTextLabel?.text = t.hidden ? (ru ? "Скрыта" : "Hidden") : PGStatistics.Topic.score(mode.selectedSegmentIndex == 1 ? t.recent : t.total)
            if !t.hidden && t.total != 0 { cell.detailTextLabel?.textColor = t.total > 0 ? .systemGreen : .systemOrange }
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.section == 1 else { return }
        let detail = PGTopicScreen(model: model, topic: topics[indexPath.row], russian: ru)
        detail.browse = browse
        navigationController?.pushViewController(detail, animated: true)
    }
}

private final class PGTopicScreen: UITableViewController {
    private let model: PGStatisticsModel
    var browse: ((UInt16, String) -> Void)?
    private var topic: PGStatistics.Topic
    private let ru: Bool
    private let stepper = UIStepper()
    init(model: PGStatisticsModel, topic: PGStatistics.Topic, russian: Bool) {
        self.model = model
        self.topic = topic
        self.ru = russian
        super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = topic.name
        stepper.minimumValue = -12
        stepper.maximumValue = 12
        stepper.stepValue = 1
        stepper.value = topic.manual
        stepper.addTarget(self, action: #selector(change), for: .valueChanged)
    }
    private func manualTitle() -> String { (ru ? "Вручную  " : "Manual  ") + PGStatistics.Topic.score(topic.manual) }
    @objc private func change() {
        topic.manual = stepper.value
        model.adjust(topic.id, by: topic.manual)
        tableView.cellForRow(at: IndexPath(row: 0, section: 0))?.textLabel?.text = manualTitle()
        tableView.reloadSections(IndexSet(integer: 1), with: .none)
    }
    override func numberOfSections(in tableView: UITableView) -> Int { 3 }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 4 }
        return section == 1 ? 4 : topic.count.lines(ru).count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if section == 0 { return ru ? "Приоритет" : "Priority" }
        return section == 1 ? (ru ? "Баллы" : "Scores") : (ru ? "Активность" : "Activity")
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return ru ? "От −12 до +12. Поправка действует до сброса. Скрытые темы исключены при любом весе. Изменения применятся при обновлении ленты." : "From −12 to +12 until reset. Hidden topics are excluded at any weight. Changes apply on refresh." }
        guard section == 1 else { return nil }
        return ru ? "Итог включает активность, импорт и поправку. Недавние интересы влияют отдельно. Лайк даёт +5, комментарий +3, отправка +7. Общая оценка клипа ограничена 8 баллами. Явная отметка заменяет её на +10 или −15. Баллы распределяются между темами и со временем затухают." : "The total includes activity, import and your adjustment. Recent interests are scored separately. Likes add 5, comments 3, shares 7, capped at 8 per clip. Explicit feedback overrides this with +10 or −15. Scores are shared across topics and decay over time."
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if indexPath.section == 0 {
            if indexPath.row == 3 {
                cell.textLabel?.text = ru ? "Смотреть клипы по теме" : "Browse clips in this topic"
                cell.textLabel?.textColor = .systemBlue
                cell.imageView?.image = UIImage(systemName: "play.rectangle.fill")
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            } else if indexPath.row == 0 {
                cell.textLabel?.text = manualTitle()
                cell.accessoryView = stepper
            } else {
                cell.selectionStyle = .default
                if indexPath.row == 1 { cell.textLabel?.text = ru ? "Сбросить поправку" : "Reset adjustment" }
                else if topic.hidden { cell.textLabel?.text = ru ? "Вернуть тему" : "Unhide topic" }
                else { cell.textLabel?.text = ru ? "Скрыть тему" : "Hide topic" }
                cell.textLabel?.textColor = .systemBlue
            }
        } else if indexPath.section == 1 {
            let names = ru ? ["Активность", "Из импорта", "Итог", "Недавние интересы"] : ["Activity", "Imported", "Total", "Recent interests"]
            let values = [topic.learned, topic.imported, topic.total, topic.recent]
            cell.textLabel?.text = names[indexPath.row]
            cell.detailTextLabel?.text = PGStatistics.Topic.score(values[indexPath.row])
        } else {
            let row = topic.count.lines(ru)[indexPath.row]
            cell.textLabel?.text = row.0
            cell.detailTextLabel?.text = row.1
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard indexPath.section == 0 else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.row == 3 {
            if topic.hidden {
                let alert = UIAlertController(title: ru ? "Эта тема скрыта" : "Topic hidden",
                    message: ru ? "Нажмите «Вернуть тему», чтобы смотреть клипы." : "Choose Unhide topic first.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            } else {
                let open = browse, chosen = topic
                dismiss(animated: true) { open?(chosen.id, chosen.name) }
            }
            return
        }
        if indexPath.row == 1 { stepper.value = 0; change() }
        if indexPath.row == 2 {
            model.toggle(topic: topic.id)
            topic.hidden.toggle()
            tableView.reloadRows(at: [indexPath], with: .fade)
        }
    }
}

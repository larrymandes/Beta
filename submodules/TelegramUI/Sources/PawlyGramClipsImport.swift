import UIKit
import UniformTypeIdentifiers

protocol PGInterestModel: AnyObject {
    func apply(_ value: PGInterests, reset: Bool)
    func export(_ completion: @escaping (PGInterests) -> Void)
}

// Guest pages are optional. Never use a user's Telegram session, web login or cookies.
private final class PGGuestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class PGRepostLoader {
    enum Failure: Error { case profile, unavailable, incomplete, empty }
    static let limit = 500
    let progress: (Int, Int, Int) -> Void
    let result: (Result<PGRepostSummary, Failure>) -> Void
    private let session: URLSession
    private let worker = DispatchQueue(label: "PawlyGram.Reposts", qos: .userInitiated)
    private var summary = PGRepostSummary()
    private var cursors = Set<String>()
    private let start = ProcessInfo.processInfo.systemUptime
    private var cancelled = false

    init(progress: @escaping (Int, Int, Int) -> Void, result: @escaping (Result<PGRepostSummary, Failure>) -> Void) {
        self.progress = progress
        self.result = result
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
        session = URLSession(configuration: config, delegate: PGGuestDelegate(), delegateQueue: nil)
    }

    static func name(_ input: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.contains("/") {
            if !name.contains("://") { name = "https://" + name }
            guard let url = URLComponents(string: name), url.scheme?.lowercased() == "https",
                  ["www.tiktok.com", "tiktok.com", "m.tiktok.com"].contains(url.host?.lowercased() ?? ""),
                  url.port == nil, url.user == nil, url.password == nil, url.path.hasPrefix("/@") else { return nil }
            name = String(url.path.dropFirst())
            if name.hasSuffix("/") { name.removeLast() }
        }
        if name.hasPrefix("@") { name.removeFirst() }
        guard name.range(of: #"^[a-zA-Z0-9_.]{1,64}$"#, options: .regularExpression) != nil,
              !name.hasSuffix(".") else { return nil }
        return name.lowercased()
    }

    func cancel() {
        session.invalidateAndCancel()
        worker.async { [weak self] in self?.cancelled = true }
    }

    private func finish(_ value: Result<PGRepostSummary, Failure>) {
        guard !cancelled else { return }
        cancelled = true
        session.invalidateAndCancel()
        DispatchQueue.main.async { [result] in result(value) }
    }

    private func request(_ url: URL, referrer: String?, process: @escaping (Data) -> Void) {
        var request = URLRequest(url: url)
        if let referrer { request.setValue(referrer, forHTTPHeaderField: "Referer") }
        session.dataTask(with: request) { [weak self] data, response, error in
            self?.worker.async { [weak self] in
                guard let self, !self.cancelled else { return }
                guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
                      let data, !data.isEmpty, data.count <= 12 * 1024 * 1024 else {
                    self.finish(.failure(self.summary.count > 0 ? .incomplete : .unavailable))
                    return
                }
                process(data)
            }
        }.resume()
    }

    func load(_ input: String) {
        guard let name = Self.name(input), let url = URL(string: "https://www.tiktok.com/@" + name) else {
            finish(.failure(.profile))
            return
        }
        request(url, referrer: nil) { [weak self] data in
            guard let self else { return }
            guard let html = String(data: data, encoding: .utf8),
                  let marker = html.range(of: #"id="__UNIVERSAL_DATA_FOR_REHYDRATION__""#),
                  let open = html[marker.upperBound...].firstIndex(of: ">"),
                  let end = html[open...].range(of: "</script>"),
                  let root = try? JSONSerialization.jsonObject(with: Data(html[html.index(after: open)..<end.lowerBound].utf8)) as? [String: Any],
                  let scope = root["__DEFAULT_SCOPE__"] as? [String: Any],
                  let detail = scope["webapp.user-detail"] as? [String: Any],
                  let info = detail["userInfo"] as? [String: Any],
                  let user = info["user"] as? [String: Any],
                  (user["uniqueId"] as? String)?.lowercased() == name,
                  user["privateAccount"] as? Bool == false,
                  let key = user["secUid"] as? String, !key.isEmpty else { self.finish(.failure(.profile)); return }
            self.page(key, referrer: url.absoluteString, cursor: "0")
        }
    }

    private func page(_ key: String, referrer: String, cursor: String) {
        guard !cancelled else { return }
        guard cursors.count < 40, cursors.insert(cursor).inserted, cursor.count <= 128,
              var components = URLComponents(string: "https://www.tiktok.com/api/repost/item_list/") else {
            finish(.failure(.incomplete))
            return
        }
        components.queryItems = [URLQueryItem(name: "aid", value: "1988"), URLQueryItem(name: "secUid", value: key),
                                 URLQueryItem(name: "count", value: "30"), URLQueryItem(name: "cursor", value: cursor)]
        guard let url = components.url else { finish(.failure(.unavailable)); return }
        request(url, referrer: referrer) { [weak self] data in
            guard let self else { return }
            guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  ((value["statusCode"] ?? value["status_code"]) as? NSNumber)?.intValue == 0,
                  let more = value["hasMore"] as? Bool, let topics = PGTopics.shared else {
                self.finish(.failure(.unavailable))
                return
            }
            let items = value["itemList"] as? [[String: Any]] ?? []
            for item in items.prefix(100) where self.summary.count < Self.limit {
                self.summary.analyze(item, topics: topics)
            }
            let count = self.summary.count, matched = self.summary.matched
            if !more || count >= Self.limit {
                self.finish(matched == 0 ? .failure(.empty) : .success(self.summary))
                return
            }
            let elapsed = ProcessInfo.processInfo.systemUptime - self.start
            let eta = count > 0 ? Int(ceil(elapsed * Double(Self.limit - count) / Double(count))) : 0
            DispatchQueue.main.async { [progress = self.progress] in progress(count, matched, eta) }
            guard let next = value["cursor"] as? String ?? (value["cursor"] as? NSNumber)?.stringValue, !next.isEmpty else {
                self.finish(.failure(.incomplete))
                return
            }
            self.worker.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.page(key, referrer: referrer, cursor: next) }
        }
    }
}

final class PGInterestScreen: UIViewController, UIDocumentPickerDelegate {
    private let model: PGInterestModel
    private let command: String
    private let ru: Bool
    private let caption = UILabel()
    private let detail = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let field = UITextField()
    private let action = UIButton(type: .system)
    private let icon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var run: (() -> Void)?
    private var loader: PGRepostLoader?
    private var pendingURL: URL?
    private var ticket = 0

    init(model: PGInterestModel, command: String, russian: Bool) {
        self.model = model
        self.command = command
        self.ru = russian
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        loader?.cancel()
        if let url = pendingURL { try? FileManager.default.removeItem(at: url) }
    }
    private func tr(_ a: String, _ b: String) -> String { ru ? a : b }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = tr("Рекомендации", "Recommendations")
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView(arrangedSubviews: [icon, caption, field, progress, spinner, detail, action])
        stack.axis = .vertical
        stack.spacing = 18
        scroll.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 28),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48)
        ])
        for label in [caption, detail] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .medium)
        caption.font = .preferredFont(forTextStyle: .title2)
        detail.font = .preferredFont(forTextStyle: .body)
        detail.textColor = .secondaryLabel
        field.borderStyle = .roundedRect
        field.keyboardType = .URL
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.placeholder = "https://www.tiktok.com/@username"
        field.addTarget(self, action: #selector(trigger), for: .editingDidEndOnExit)
        var config = UIButton.Configuration.filled()
        config.buttonSize = .large
        config.cornerStyle = .capsule
        action.configuration = config
        action.addTarget(self, action: #selector(trigger), for: .touchUpInside)
        start()
    }

    @objc private func close() {
        ticket += 1
        loader?.cancel()
        dismiss(animated: true)
    }
    @objc private func trigger() { run?() }
    private func state(_ symbol: String, _ heading: String, _ text: String, _ button: String, _ handler: @escaping () -> Void) {
        field.isHidden = true
        progress.isHidden = true
        spinner.stopAnimating()
        icon.image = UIImage(systemName: symbol)
        caption.text = heading
        detail.text = text
        action.configuration?.title = button
        run = handler
    }

    private func start() {
        switch command {
        case "rank.reset":
            action.tintColor = .systemRed
            state("arrow.counterclockwise", tr("Начать заново?", "Start over?"),
                  tr("Очистятся интересы и отметки о просмотре в подборках. Лайки и история просмотров сохранятся.",
                     "Clear interests and watched flags for recommendations. Likes and watch history are kept."),
                  tr("Сбросить", "Reset")) { [weak self] in
                self?.model.apply(PGInterests(), reset: true)
                self?.close()
            }
        case "rank.export":
            state("square.and.arrow.up", tr("Экспорт интересов", "Export interests"),
                  tr("В файле будут названия тем в виде номеров и их веса. Делитесь им только с теми, кому доверяете.",
                     "Your file will contain topic numbers and weights. Only share it with people you trust."),
                  tr("Сохранить в Файлы", "Save to Files")) { [weak self] in
                self?.model.export { [weak self] value in self?.save(value) }
            }
        case "rank.import":
            state("doc.badge.plus", tr("Загрузить интересы", "Load interests"),
                  tr("Выберите JSON-файл PawlyGram. Перед применением вы увидите список основных тем.",
                     "Select a PawlyGram JSON file to preview your topics."),
                  tr("Выбрать файл", "Select file")) { [weak self] in
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json], asCopy: false)
                picker.delegate = self
                self?.present(picker, animated: true)
            }
        default:
            state("arrow.2.squarepath", tr("Репосты TikTok", "TikTok reposts"),
                  tr("Укажите открытый профиль. Телефон запросит у TikTok до 500 последних публичных репостов и определит темы локально. Вход не требуется.",
                     "Enter a public profile. Your phone will request up to 500 public reposts from TikTok and identify topics locally. No login required."),
                  tr("Проанализировать", "Analyze")) { [weak self] in self?.analyze() }
            field.isHidden = false
        }
    }

    private func failed(_ message: String) {
        state("exclamationmark.circle", tr("Профиль не изменён", "Profile unchanged"), message,
              tr("Попробовать снова", "Try again")) { [weak self] in self?.start() }
    }

    private func analyze() {
        let input = field.text ?? ""
        view.endEditing(true)
        ticket += 1
        let current = ticket
        let limit = PGRepostLoader.limit
        state("sparkles", tr("Проверяем профиль", "Checking profile"), tr("Запрашиваем репосты…", "Requesting reposts…"),
              tr("Отмена", "Cancel")) { [weak self] in
            self?.ticket += 1
            self?.loader?.cancel()
            self?.loader = nil
            self?.start()
        }
        spinner.startAnimating()
        let request = PGRepostLoader(progress: { [weak self] count, matched, seconds in
            guard let self, current == self.ticket else { return }
            self.progress.isHidden = false
            self.progress.setProgress(Float(count) / Float(limit), animated: true)
            self.caption.text = self.tr("Изучено \(count) из \(limit)", "Reviewed \(count) of \(limit)")
            self.detail.text = self.tr("С темами — \(matched)\nДо лимита примерно \(seconds) с. Если репостов меньше, закончим раньше.",
                                       "\(matched) classified\nAbout \(seconds)s to the limit. Smaller profiles finish earlier.")
        }, result: { [weak self] result in
            guard let self, current == self.ticket else { return }
            self.loader = nil
            switch result {
            case let .success(summary):
                self.preview(summary.interests, self.tr("Репостов — \(summary.count), с темами — \(summary.matched)",
                                                       "\(summary.count) reposts, \(summary.matched) classified"))
            case .failure(.profile):
                self.failed(self.tr("Проверьте ссылку и доступность публичного профиля.", "Check the profile link and public visibility."))
            case .failure(.empty):
                self.failed(self.tr("Нет открытых репостов с распознанными темами.", "No public reposts with recognizable topics."))
            case .failure:
                self.failed(self.tr("TikTok не вернул все данные. Повторите позже или загрузите файл интересов.", "TikTok did not return all the data. Retry later or import a file."))
            }
        })
        loader = request
        request.load(input)
    }

    private func preview(_ value: PGInterests, _ message: String) {
        guard let topics = PGTopics.shared, !value.topics.isEmpty else {
            failed(tr("В файле нет тем PawlyGram.", "No PawlyGram topics in this file."))
            return
        }
        let names = value.topics.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(6).compactMap { pair in
            UInt16(pair.key).flatMap { topics.names[$0] }
        }
        let body = [message, names.joined(separator: "  ·  "),
                    tr("Заменит прошлый импорт. Ваши действия в Клипах продолжат учитываться.", "Replaces the previous import. Your activity in Clips still counts.")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        state("checkmark.circle", tr("Темы подобраны", "Topics ready"), body, tr("Применить", "Apply")) { [weak self] in
            guard let self else { return }
            self.model.apply(value, reset: false)
            self.state("checkmark.circle.fill", self.tr("Интересы сохранены", "Interests saved"),
                       self.tr("С включённой персональной лентой следующая подборка «Для вас» учтёт эти темы.", "When personalization is enabled, your next For You selection will include these topics."),
                       self.tr("Готово", "Done")) { [weak self] in self?.close() }
        }
    }

    private func save(_ value: PGInterests) {
        guard !value.topics.isEmpty else {
            failed(tr("Сначала посмотрите клипы или импортируйте интересы.", "Watch some indexed clips or import interests first."))
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PawlyGram-\(UUID().uuidString).json")
        do {
            try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtection])
            pendingURL = url
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        } catch { failed(tr("Не удалось создать файл.", "Could not create file.")) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        if command == "rank.export" { close(); return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            guard let topics = PGTopics.shared, url.isFileURL,
                  let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 && size <= 131072 else {
                throw PGSnapshot.Failure.length
            }
            let value = try PGInterests.decode(Data(contentsOf: url), known: Set(topics.names.keys))
            preview(value, tr("Тем в файле — \(value.topics.count)", "\(value.topics.count) topics in the file"))
        } catch { failed(tr("Выберите корректный файл PawlyGram до 128 КБ.", "Select a valid PawlyGram file up to 128 KB.")) }
    }
}

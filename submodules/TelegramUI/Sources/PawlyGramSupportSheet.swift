import UIKit
import Display
import AppBundle
import TelegramPresentationData
import PresentationDataUtils
import SolidRoundedButtonNode

// Use the same navigation and sheet controls as the Clips discussion. Content
// scrolls independently of the button and never scales with the sheet height.
final class PawlyGramSupportSheet: UIViewController {
    private let theme: PresentationTheme
    private let russian: Bool
    private let openLink: (String) -> Void
    private var playbackGeneration = 0
    private let stickerHost = UIView()
    private let poster = UIImageView(image: PawlyGramSupportBadge.heroPoster)
    private let button: SolidRoundedButtonView
    private var particles: CAEmitterLayer?
    private var buttonWidth: CGFloat = 0

    static func present(from presenter: UIViewController, theme: PresentationTheme, russian: Bool, openLink: @escaping (String) -> Void) {
        guard presenter.presentedViewController == nil,
              !((presenter as? UINavigationController)?.topViewController is PawlyGramSupportSheet) else { return }
        let controller = PawlyGramSupportSheet(theme: theme, russian: russian, openLink: openLink)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.overrideUserInterfaceStyle = theme.overallDarkAppearance ? .dark : .light
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            if #available(iOS 16.0, *) {
                // Only the copy scrolls. A second detent would move the
                // action when a pan transfers between the scroll view and sheet.
                sheet.detents = [.custom { min(660, $0.maximumDetentValue) }]
            } else {
                sheet.detents = [.large()]
            }
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        presenter.present(navigation, animated: true)
    }

    private init(theme: PresentationTheme, russian: Bool, openLink: @escaping (String) -> Void) {
        self.theme = theme
        self.russian = russian
        self.openLink = openLink
        self.button = SolidRoundedButtonView(title: russian ? "Открыть канал PawlyGram" : "Open PawlyGram Channel",
            theme: SolidRoundedButtonTheme(theme: theme), height: 50, cornerRadius: 11)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func tr(_ ru: String, _ en: String) -> String { russian ? ru : en }

    private func label(_ text: String, size: CGFloat, weight: UIFont.Weight, secondary: Bool = false) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.text = text
        label.textColor = secondary ? theme.list.itemSecondaryTextColor : theme.list.itemPrimaryTextColor
        label.font = UIFontMetrics(forTextStyle: size > 20 ? .title2 : .body).scaledFont(for: .systemFont(ofSize: size, weight: weight))
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    private func feature(_ name: String, _ title: String, _ text: String) -> UIView {
        let image = UIImage(bundleImageName: "Chat/Context Menu/" + name)?.withRenderingMode(.alwaysTemplate)
        let icon = UIImageView(image: image)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = theme.list.itemAccentColor
        icon.widthAnchor.constraint(equalToConstant: 27).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 27).isActive = true
        let copy = UIStackView(arrangedSubviews: [
            label(title, size: 16, weight: .semibold),
            label(text, size: 15, weight: .regular, secondary: true)
        ])
        copy.axis = .vertical
        copy.spacing = 3
        let row = UIStackView(arrangedSubviews: [icon, copy])
        row.alignment = .top
        row.spacing = 14
        return row
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.list.plainBackgroundColor
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeSheet))

        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let hero = UIView()
        hero.heightAnchor.constraint(equalToConstant: 108).isActive = true
        stickerHost.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(stickerHost)
        poster.translatesAutoresizingMaskIntoConstraints = false
        poster.contentMode = .scaleAspectFit
        poster.isAccessibilityElement = false
        stickerHost.addSubview(poster)

        let heading = label(tr("Поддержка PawlyGram", "Supporting PawlyGram"), size: 24, weight: .bold)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        let intro = label(tr("Собачка рядом с именем — знак благодарности за вклад в развитие PawlyGram.",
                             "The puppy next to a name is our way of thanking someone who helped PawlyGram grow."), size: 16, weight: .regular)
        intro.textAlignment = .center

        let help = feature("Gift", tr("Как помочь", "How to help"),
            tr("Расскажите друзьям о PawlyGram или предложите идею владельцу проекта. Платежи пока не принимаем.",
               "Share PawlyGram with friends or suggest an idea to the owner. Payments aren’t open yet."))
        let owner = UIButton(type: .system)
        owner.setTitle("@fucklarin", for: .normal)
        owner.setTitleColor(theme.list.itemAccentColor, for: .normal)
        owner.titleLabel?.font = .preferredFont(forTextStyle: .body)
        owner.titleLabel?.adjustsFontForContentSizeCategory = true
        owner.contentHorizontalAlignment = .leading
        owner.accessibilityLabel = tr("Открыть чат с владельцем проекта, @fucklarin", "Chat with the owner, @fucklarin")
        owner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        owner.addTarget(self, action: #selector(contactOwner), for: .touchUpInside)
        let contact = UIView()
        owner.translatesAutoresizingMaskIntoConstraints = false
        contact.addSubview(owner)
        NSLayoutConstraint.activate([
            owner.leadingAnchor.constraint(equalTo: contact.leadingAnchor, constant: 41),
            owner.trailingAnchor.constraint(equalTo: contact.trailingAnchor),
            owner.topAnchor.constraint(equalTo: contact.topAnchor),
            owner.bottomAnchor.constraint(equalTo: contact.bottomAnchor)
        ])

        let content = UIStackView(arrangedSubviews: [
            hero, heading, intro,
            feature("Chats", tr("Где виден значок", "Where it appears"),
                tr("В профиле, чатах и комментариях к клипам у пользователей PawlyGram. Эмодзи-статус остаётся рядом.",
                   "People using PawlyGram see it on profiles, in chats and in Clips comments, next to any emoji status.")),
            feature("Privacy", tr("Как получить значок", "Getting a badge"),
                tr("Владелец проекта подтверждает поддержку и добавляет ваш Telegram ID в открытый список. Premium для этого не нужен.",
                   "The owner confirms your support and adds your Telegram ID to the public list of supporters. Premium is optional.")),
            help, contact
        ])
        content.axis = .vertical
        content.spacing = 18
        content.setCustomSpacing(0, after: help)
        content.setCustomSpacing(8, after: hero)
        content.setCustomSpacing(7, after: heading)
        content.setCustomSpacing(24, after: intro)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        button.pressed = { [weak self] in self?.open("https://t.me/pawlygram") }
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        let safe = view.safeAreaLayoutGuide
        let frame = scroll.frameLayoutGuide
        let guide = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            poster.leadingAnchor.constraint(equalTo: stickerHost.leadingAnchor),
            poster.trailingAnchor.constraint(equalTo: stickerHost.trailingAnchor),
            poster.topAnchor.constraint(equalTo: stickerHost.topAnchor),
            poster.bottomAnchor.constraint(equalTo: stickerHost.bottomAnchor),
            stickerHost.widthAnchor.constraint(equalToConstant: 96),
            stickerHost.heightAnchor.constraint(equalToConstant: 96),
            stickerHost.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            stickerHost.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: button.topAnchor, constant: -8),
            content.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -10),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -24),
            content.widthAnchor.constraint(equalTo: frame.widthAnchor, constant: -48),
            button.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            button.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
            button.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            button.heightAnchor.constraint(equalToConstant: 50)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let particles { PawlyGramSupportBadge.layoutParticles(particles, in: stickerHost.bounds) }
        if button.bounds.width > 0 && buttonWidth != button.bounds.width {
            buttonWidth = button.bounds.width
            _ = button.updateLayout(width: buttonWidth, transition: .immediate)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateMotion()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopMotion()
    }

    private func stopMotion() {
        playbackGeneration &+= 1
        poster.layer.removeAnimation(forKey: "dog")
        particles?.removeFromSuperlayer()
        particles = nil
    }

    @objc private func updateMotion() {
        guard view.window != nil, !UIAccessibility.isReduceMotionEnabled else {
            stopMotion()
            return
        }
        guard particles == nil else { return }
        let stars = PawlyGramSupportBadge.makeParticles(large: true)
        PawlyGramSupportBadge.layoutParticles(stars, in: stickerHost.bounds)
        stickerHost.layer.insertSublayer(stars, at: 0)
        particles = stars

        // Never hide the poster, even for one run-loop tick. Core Animation
        // temporarily replaces the image contents only once every frame exists.
        playbackGeneration &+= 1
        let token = playbackGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            let frames = PawlyGramBadgeArt.makeHeroFrames()
            guard frames.count == 60 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.playbackGeneration == token, self.view.window != nil,
                      !UIAccessibility.isReduceMotionEnabled else { return }
                let animation = CAKeyframeAnimation(keyPath: "contents")
                animation.values = frames
                animation.calculationMode = .discrete
                animation.duration = 3
                self.poster.layer.add(animation, forKey: "dog")
            }
        }
    }

    @objc private func closeSheet() { dismiss(animated: true) }
    @objc private func contactOwner() { open("https://t.me/fucklarin") }

    private func open(_ url: String) {
        let navigate = openLink
        dismiss(animated: true) { navigate(url) }
    }
}

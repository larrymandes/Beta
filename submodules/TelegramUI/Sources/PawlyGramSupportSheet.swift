import UIKit
import AsyncDisplayKit
import Display
import AppBundle
import TelegramPresentationData
import PresentationDataUtils
import SolidRoundedButtonNode
import AnimatedStickerNode
import TelegramAnimatedStickerNode

// Use the same navigation and sheet controls as the Clips discussion. Content
// scrolls independently of the button and never scales with the sheet height.
final class PawlyGramSupportSheet: UIViewController {
    private let theme: PresentationTheme
    private let russian: Bool
    private let openLink: (String) -> Void
    private let sticker = DefaultAnimatedStickerNodeImpl()
    private let stickerHost = UIView()
    private let poster = UIImageView(image: PawlyGramSupportBadge.poster)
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
                sheet.detents = [.custom { min(690, $0.maximumDetentValue * 0.86) }, .large()]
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
        self.button = SolidRoundedButtonView(title: russian ? "Поддержать" : "Support PawlyGram",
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
        poster.contentMode = .scaleAspectFit
        stickerHost.addSubview(poster)
        stickerHost.addSubview(sticker.view)
        sticker.started = { [weak self] in self?.poster.isHidden = true }
        sticker.setup(source: AnimatedStickerNodeLocalFileSource(name: "PawlyGramSupporter"),
                      width: 288, height: 288, playbackMode: UIAccessibility.isReduceMotionEnabled ? .still(.start) : .once,
                      mode: .direct(cachePathPrefix: nil))

        let heading = label(tr("Поддержка PawlyGram", "Supporting PawlyGram"), size: 24, weight: .bold)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        let intro = label(tr("Эта собачка рядом с именем — наша благодарность за помощь в развитии PawlyGram.",
                             "The puppy next to this person’s name is our way of thanking them for supporting PawlyGram."), size: 16, weight: .regular)
        intro.textAlignment = .center
        let contact = UIButton(type: .system)
        contact.setTitle(tr("Написать @fucklarin", "Message @fucklarin"), for: .normal)
        contact.setTitleColor(theme.list.itemAccentColor, for: .normal)
        contact.titleLabel?.font = .preferredFont(forTextStyle: .body)
        contact.titleLabel?.adjustsFontForContentSizeCategory = true
        contact.titleLabel?.numberOfLines = 0
        contact.titleLabel?.textAlignment = .center
        contact.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        contact.addTarget(self, action: #selector(contactOwner), for: .touchUpInside)

        let content = UIStackView(arrangedSubviews: [
            hero, heading, intro,
            feature("Chats", tr("Рядом с вашим именем", "Beside your name"),
                tr("В PawlyGram значок виден в профиле, чатах и комментариях к клипам. Ваш эмодзи-статус остаётся рядом.",
                   "People using PawlyGram see the badge on your profile, in chats and in Clips comments, alongside your emoji status.")),
            feature("Privacy", tr("Как получить значок", "Getting a badge"),
                tr("После подтверждения поддержки владелец проекта добавит ваш Telegram ID в открытый список участников. Подписка Premium не нужна.",
                   "After confirming your support, the project owner adds your Telegram ID to the public list of supporters. Premium is optional.")),
            feature("Gift", tr("Как поддержать проект", "How to help"),
                tr("Платежи пока не принимаем. Кнопка ниже откроет канал PawlyGram, где мы расскажем о способах поддержки. По вопросам можно написать владельцу.",
                   "Payments aren’t open yet. The button below opens the PawlyGram channel for updates on how to help. You can also contact the owner.")),
            contact
        ])
        content.axis = .vertical
        content.spacing = 19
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
        let size = stickerHost.bounds.size
        if size.width > 0 && sticker.view.frame != stickerHost.bounds {
            poster.frame = stickerHost.bounds
            sticker.frame = stickerHost.bounds
            sticker.updateLayout(size: size)
        }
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
        sticker.visibility = false
        particles?.removeFromSuperlayer()
        particles = nil
    }

    @objc private func updateMotion() {
        guard view.window != nil else { return }
        if UIAccessibility.isReduceMotionEnabled {
            sticker.visibility = false
            sticker.pause()
            particles?.removeFromSuperlayer()
            particles = nil
        } else {
            if particles == nil {
                let stars = PawlyGramSupportBadge.makeParticles(large: true)
                PawlyGramSupportBadge.layoutParticles(stars, in: stickerHost.bounds)
                stickerHost.layer.insertSublayer(stars, at: 0)
                particles = stars
            }
            sticker.visibility = true
        }
    }

    @objc private func closeSheet() { dismiss(animated: true) }
    @objc private func contactOwner() { open("https://t.me/fucklarin") }

    private func open(_ url: String) {
        let navigate = openLink
        dismiss(animated: true) { navigate(url) }
    }
}

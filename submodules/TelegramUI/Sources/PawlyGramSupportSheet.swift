import UIKit
import Display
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
    private let dog = CALayer()
    private let fade = CAGradientLayer()
    private let footer = UIView()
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
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        presenter.present(navigation, animated: true)
    }

    private init(theme: PresentationTheme, russian: Bool, openLink: @escaping (String) -> Void) {
        self.theme = theme
        self.russian = russian
        self.openLink = openLink
        let indigo = UIColor(red: 0.33, green: 0.37, blue: 0.93, alpha: 1)
        let violet = UIColor(red: 0.615, green: 0.275, blue: 0.793, alpha: 1)
        let action = SolidRoundedButtonTheme(backgroundColor: indigo,
            backgroundColors: [indigo, violet], foregroundColor: .white)
        self.button = SolidRoundedButtonView(title: russian ? "Написать владельцу" : "Contact the owner",
            theme: action, height: 52, cornerRadius: 26)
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

    private func row(_ image: UIImage?, title: String, detail: String, action: Selector, separator: Bool) -> UIView {
        let control = UIButton(type: .custom)
        control.addTarget(self, action: action, for: .touchUpInside)
        control.isAccessibilityElement = true
        control.accessibilityLabel = title
        control.accessibilityValue = detail
        control.accessibilityTraits = [.button, .link]
        let icon = UIImageView(image: image)
        let arrow = UIImageView(image: UIImage(systemName: "chevron.forward",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        arrow.tintColor = theme.list.itemSecondaryTextColor.withAlphaComponent(0.65)
        let labels = UIStackView(arrangedSubviews: [
            label(title, size: 17, weight: .medium),
            label(detail, size: 14, weight: .regular, secondary: true)
        ])
        labels.axis = .vertical
        labels.spacing = 3
        let children: [UIView] = [icon, labels, arrow]
        for child in children {
            child.isUserInteractionEnabled = false
            child.translatesAutoresizingMaskIntoConstraints = false
            control.addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 16),
            icon.topAnchor.constraint(equalTo: control.topAnchor, constant: 15),
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),
            arrow.trailingAnchor.constraint(equalTo: control.trailingAnchor, constant: -15),
            arrow.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            arrow.widthAnchor.constraint(equalToConstant: 9),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 15),
            labels.trailingAnchor.constraint(equalTo: arrow.leadingAnchor, constant: -10),
            labels.topAnchor.constraint(equalTo: control.topAnchor, constant: 13),
            labels.bottomAnchor.constraint(equalTo: control.bottomAnchor, constant: -13)
        ])
        if separator {
            let line = UIView()
            line.isUserInteractionEnabled = false
            line.backgroundColor = theme.list.itemBlocksSeparatorColor
            line.translatesAutoresizingMaskIntoConstraints = false
            control.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: labels.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                line.bottomAnchor.constraint(equalTo: control.bottomAnchor),
                line.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale))
            ])
        }
        control.addTarget(self, action: #selector(highlightRow(_:)), for: [.touchDown, .touchDragEnter])
        control.addTarget(self, action: #selector(resetRow(_:)), for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel])
        return control
    }

    @objc private func highlightRow(_ control: UIButton) {
        control.backgroundColor = theme.list.itemPrimaryTextColor.withAlphaComponent(0.07)
    }

    @objc private func resetRow(_ control: UIButton) {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.15) { control.backgroundColor = .clear }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let background = theme.overallDarkAppearance ? UIColor(white: 0.105, alpha: 1) : theme.list.blocksBackgroundColor
        navigationController?.view.backgroundColor = background
        view.backgroundColor = background
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(closeSheet))

        let scroll = UIScrollView()
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let hero = UIView()
        hero.heightAnchor.constraint(equalToConstant: 102).isActive = true
        stickerHost.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(stickerHost)
        dog.contents = PawlyGramSupportBadge.heroPoster.cgImage
        dog.contentsGravity = .resize
        stickerHost.layer.addSublayer(dog)

        let heading = label(tr("Этот пользователь поддержал PawlyGram", "This user supports PawlyGram"), size: 21, weight: .bold)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        let intro = label(tr("Собачка рядом с именем — наша благодарность за помощь проекту. В комментариях рядом с ней виден ваш статус Telegram или закреплённый подарок. С аватарки можно открыть истории, которые вы разрешили смотреть.",
                             "The puppy next to a name is our way of saying thanks. Your Telegram status or displayed gift appears next to it in comments. People who can already see your stories can open them from your picture."), size: 16, weight: .regular)
        intro.textAlignment = .center
        let section = label(tr("КАК ПОМОЧЬ ПРОЕКТУ", "HOW TO HELP"), size: 13, weight: .regular, secondary: true)
        section.textColor = theme.list.sectionHeaderTextColor
        section.accessibilityTraits = .header

        let card = UIStackView(arrangedSubviews: [
            row(PresentationResourcesSettings.bot, title: tr("Обратная связь", "Give feedback"),
                detail: tr("Нашли ошибку в бета-версии или придумали улучшение? Напишите в @pawlygrambot.",
                           "Found a bug in the beta or have an idea? Tell @pawlygrambot."),
                action: #selector(feedback), separator: true),
            row(PresentationResourcesSettings.links, title: tr("Сайт PawlyGram", "PawlyGram website"),
                detail: tr("Установка на iOS и возможности клиента на pawlygram.lol.",
                           "Explore features and installation for iOS at pawlygram.lol."),
                action: #selector(website), separator: true),
            row(PresentationResourcesSettings.support, title: tr("Связаться с владельцем", "Contact the owner"),
                detail: tr("Напишите @fucklarin. Поддержать проект можно криптовалютой, звёздами Telegram или подарками на сумму от 5 долларов.",
                           "Contact @fucklarin to contribute the equivalent of $5 or more in crypto, Telegram Stars or gifts."),
                action: #selector(contactOwner), separator: false)
        ])
        card.axis = .vertical
        card.backgroundColor = theme.overallDarkAppearance ? UIColor(white: 0.165, alpha: 1) : theme.list.itemBlocksBackgroundColor
        card.layer.cornerRadius = 24
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        let note = label(tr("Владелец сам решает, кому выдать значок. Перевод его не гарантирует. Получить значок можно и за помощь проекту, например за подробный разбор ошибки. При выдаче ваш Telegram ID появится в открытом списке.",
                            "The owner decides who receives a badge. A contribution does not guarantee one. Helpful work such as detailed bug reports also counts. When a badge is awarded, your Telegram ID appears on a public list."),
                         size: 13, weight: .regular, secondary: true)
        func inset(_ label: UILabel) -> UIView {
            let wrapper = UIStackView(arrangedSubviews: [label])
            wrapper.isLayoutMarginsRelativeArrangement = true
            wrapper.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
            return wrapper
        }
        let subtitle = inset(intro)
        let content = UIStackView(arrangedSubviews: [hero, inset(heading), subtitle, inset(section), card, inset(note)])
        content.axis = .vertical
        content.spacing = 10
        content.setCustomSpacing(24, after: subtitle)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        // Keep the action on the sheet, independent of scrolling and bounce.
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.isUserInteractionEnabled = false
        view.addSubview(footer)
        fade.colors = [background.withAlphaComponent(0).cgColor, background.withAlphaComponent(0.97).cgColor, background.cgColor]
        fade.locations = [0, 0.35, 1]
        footer.layer.addSublayer(fade)
        button.pressed = { [weak self] in self?.contactOwner() }
        button.layer.cornerRadius = 26
        button.clipsToBounds = true
        button.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(button)
        let safe = view.safeAreaLayoutGuide
        let guide = scroll.contentLayoutGuide
        scroll.verticalScrollIndicatorInsets.bottom = 86
        NSLayoutConstraint.activate([
            stickerHost.widthAnchor.constraint(equalToConstant: 88),
            stickerHost.heightAnchor.constraint(equalToConstant: 88),
            stickerHost.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            stickerHost.centerYAnchor.constraint(equalTo: hero.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: safe.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            content.topAnchor.constraint(equalTo: guide.topAnchor),
            content.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -108),
            content.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            button.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 28),
            button.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -28),
            button.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            button.heightAnchor.constraint(equalToConstant: 52),
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.topAnchor.constraint(equalTo: button.topAnchor, constant: -30),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(updateMotion), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Poster and atlas share a 176px canvas. The resting face is centred
        // at y=102.5, not y=88. Keep that optical centre on the particle orbit.
        let bounds = stickerHost.bounds
        dog.frame = bounds.offsetBy(dx: 0, dy: -bounds.height * 14.5 / 176)
        fade.frame = footer.bounds
        CATransaction.commit()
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
        restorePoster()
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

        // Decode one immutable atlas off the main queue. Only the normalized
        // source rectangle changes during playback. Release it after one pass.
        playbackGeneration &+= 1
        let token = playbackGeneration
        DispatchQueue.global(qos: .userInitiated).async {
            guard let atlas = PawlyGramBadgeArt.loadHeroAtlas() else { return }
            let frames: [NSValue] = (0 ..< 180).map { frame in
                let x = CGFloat(frame % 15 * 180 + 2) / CGFloat(atlas.width)
                let y = CGFloat(frame / 15 * 180 + 2) / CGFloat(atlas.height)
                return NSValue(cgRect: CGRect(x: x, y: y, width: 176 / CGFloat(atlas.width), height: 176 / CGFloat(atlas.height)))
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.playbackGeneration == token, self.view.window != nil,
                      !UIAccessibility.isReduceMotionEnabled else { return }
                let animation = CAKeyframeAnimation(keyPath: "contentsRect")
                animation.values = frames + [frames[0]]
                let settle = CAKeyframeAnimation(keyPath: "position.x")
                settle.isAdditive = true
                let offset = -self.stickerHost.bounds.width * 9.5 / 176
                settle.values = [0.0, 0.0, Double(offset), 0.0]
                settle.keyTimes = [0, 0.93, NSNumber(value: 179.0 / 181.0), 1]
                settle.duration = 3
                animation.calculationMode = .discrete
                animation.duration = 3
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self, self.playbackGeneration == token else { return }
                    self.restorePoster()
                }
                self.dog.contents = atlas
                self.dog.contentsRect = frames[0].cgRectValue
                self.dog.add(settle, forKey: "settle")
                self.dog.add(animation, forKey: "dog")
                CATransaction.commit()
            }
        }
    }

    private func restorePoster() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dog.removeAnimation(forKey: "settle")
        dog.removeAnimation(forKey: "dog")
        dog.contents = PawlyGramSupportBadge.heroPoster.cgImage
        dog.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        CATransaction.commit()
    }

    @objc private func website() { open("https://pawlygram.lol/") }
    @objc private func feedback() { open("https://t.me/pawlygrambot?start=feedback") }
    @objc private func closeSheet() { dismiss(animated: true) }
    @objc private func contactOwner() { open("https://t.me/fucklarin") }

    private func open(_ url: String) {
        let navigate = openLink
        dismiss(animated: true) { navigate(url) }
    }
}

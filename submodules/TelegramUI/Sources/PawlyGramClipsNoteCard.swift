import UIKit

/// Owner-initiated mock-up, fetched only through a private editor receipt.
final class PGClipNoteCard: UIControl {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
    private let headline = UILabel()
    private let detail = UILabel()
    private let badge = UIButton(type: .custom)
    private let close = UIButton(type: .custom)
    private let ring = CAShapeLayer()
    private let accentColor = UIColor(red: 0.39, green: 0.82, blue: 1, alpha: 1)
    private var start: TimeInterval = 0
    private var ru = false
    private var note: PGNotePreview?
    private(set) var clip: String?
    var onClose: (() -> Void)?
    var onInfo: ((PGNotePreview, Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        isHidden = true
        clipsToBounds = true
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous
        blur.isUserInteractionEnabled = false
        blur.contentView.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        addSubview(blur)
        headline.font = .systemFont(ofSize: 14, weight: .semibold)
        detail.font = .systemFont(ofSize: 14)
        detail.numberOfLines = 2
        detail.lineBreakMode = .byTruncatingTail
        for label in [headline, detail] {
            label.textColor = .white
            label.isAccessibilityElement = false
            addSubview(label)
        }
        let open = openButton
        open.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        open.frame = bounds
        open.addTarget(self, action: #selector(openDetails), for: .touchUpInside)
        addSubview(open)
        badge.titleLabel?.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.setTitleColor(accentColor, for: .normal)
        badge.showsMenuAsPrimaryAction = true
        addSubview(badge)
        close.tintColor = accentColor
        close.setTitleColor(accentColor, for: .disabled)
        close.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        close.addTarget(self, action: #selector(closeCard), for: .touchUpInside)
        ring.strokeColor = accentColor.cgColor
        ring.fillColor = UIColor.clear.cgColor
        ring.lineWidth = 1.6
        ring.lineCap = .round
        close.layer.addSublayer(ring)
        addSubview(close)
        isAccessibilityElement = false
    }

    private let openButton = UIButton(type: .custom)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        openButton.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 44), height: bounds.height)
        let available = max(0, bounds.width - 56)
        let badgeWidth = ceil(badge.intrinsicContentSize.width) + 10
        let titleWidth = max(0, min(available - badgeWidth - 3, ceil(headline.intrinsicContentSize.width)))
        headline.frame = CGRect(x: 13, y: 9, width: titleWidth, height: 18)
        badge.frame = CGRect(x: headline.frame.maxX + 3, y: 0, width: badgeWidth, height: 36)
        detail.frame = CGRect(x: 13, y: 29, width: available, height: min(52, bounds.height - 37))
        close.frame = CGRect(x: bounds.width - 44, y: 0, width: 44, height: bounds.height)
        ring.frame = close.bounds
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 22, y: bounds.midY), radius: 11,
                                 startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
    }

    private func tr(_ russian: String, _ english: String) -> String { ru ? russian : english }

    func display(_ item: PGNotePreview, on id: String, russian: Bool, uptime: TimeInterval) {
        ru = russian
        note = item
        clip = id
        start = uptime
        headline.text = item.title
        detail.text = item.text
        badge.setTitle(tr("Пример", "Preview") + " ⋮", for: .normal)
        badge.accessibilityLabel = tr("Действия с примером", "Preview actions")
        openButton.accessibilityLabel = [tr("Пример", "Preview"), item.title, item.text].joined(separator: ". ")
        openButton.accessibilityHint = tr("Показать ссылку", "Show link")
        close.isEnabled = false
        close.setImage(nil, for: .normal)
        close.setTitle(nil, for: .normal)
        ring.isHidden = false
        refreshMenu(item)
        advance(uptime)
        setNeedsLayout()
        isHidden = false
        if !UIAccessibility.isReduceMotionEnabled {
            alpha = 0
            UIView.animate(withDuration: 0.18) { self.alpha = 1 }
        }
    }

    private func refreshMenu(_ item: PGNotePreview) {
        var actions = [
            UIAction(title: tr("О карточке", "Card details"), image: UIImage(systemName: "info.circle")) { [weak self] _ in
                self?.onInfo?(item, false)
            },
            UIAction(title: tr("Скопировать ссылку", "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = item.url
            }
        ]
        if close.isEnabled {
            actions.append(UIAction(title: tr("Скрыть", "Hide"), image: UIImage(systemName: "xmark.circle")) { [weak self] _ in
                if self?.note == item { self?.closeCard() }
            })
        }
        badge.menu = UIMenu(title: tr("Только для вас", "Private preview"), children: actions)
    }

    func advance(_ uptime: TimeInterval) {
        guard let note, !close.isEnabled else { return }
        let left = UIAccessibility.isVoiceOverRunning ? 0 : max(0, 3 - (uptime - start))
        if left > 0 {
            let seconds = String(Int(ceil(left)))
            close.setTitle(seconds, for: .disabled)
            close.accessibilityLabel = tr("Закрыть через ", "Close in ") + seconds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.strokeEnd = CGFloat(left / 3)
            CATransaction.commit()
        } else {
            ring.isHidden = true
            close.isEnabled = true
            close.setTitle(nil, for: .disabled)
            close.setImage(UIImage(systemName: "xmark"), for: .normal)
            close.accessibilityLabel = tr("Закрыть пример", "Dismiss note")
            refreshMenu(note)
        }
    }

    @objc private func closeCard() { onClose?() }
    @objc private func openDetails() { if let note { onInfo?(note, true) } }
}

import UIKit

// The action area is in the scroll view so short displays and larger text
// sizes never hide an agreement or a retry button behind the tab bar.
final class PGClipStatusPanel: UIScrollView {
    private let stack = UIStackView()
    private let artwork = UIImageView()
    private let heading = UILabel()
    private let detail = UILabel()
    private let card = UIStackView()
    private let primary = UIButton(type: .system)
    private let secondary = UIButton(type: .system)
    private let link = UIButton(type: .system)
    var external: (() -> Void)?
    private let gradient = CAGradientLayer()
    var action: (() -> Void)?
    var retry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        stack.axis = .vertical
        stack.spacing = 16
        addSubview(stack)
        artwork.contentMode = .scaleAspectFit
        artwork.tintColor = .systemBlue
        artwork.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 64, weight: .medium)
        artwork.heightAnchor.constraint(equalToConstant: 94).isActive = true
        heading.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 27, weight: .bold))
        heading.accessibilityTraits = .header
        detail.font = .preferredFont(forTextStyle: .body)
        detail.textColor = .secondaryLabel
        for label in [heading, detail] {
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
        }
        card.axis = .vertical
        card.backgroundColor = UIColor(white: 0.115, alpha: 1)
        card.layer.cornerRadius = 22
        card.layer.cornerCurve = .continuous
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
        card.spacing = 16
        for button in [primary, secondary, link] {
            button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.7
            button.heightAnchor.constraint(equalToConstant: 50).isActive = true
        }
        gradient.colors = [UIColor(red: 0.15, green: 0.51, blue: 1, alpha: 1).cgColor, UIColor(red: 0.44, green: 0.35, blue: 0.92, alpha: 1).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        primary.layer.insertSublayer(gradient, at: 0)
        primary.layer.cornerRadius = 25
        primary.clipsToBounds = true
        primary.setTitleColor(.white, for: .normal)
        primary.addTarget(self, action: #selector(activate), for: .touchUpInside)
        secondary.addTarget(self, action: #selector(checkAgain), for: .touchUpInside)
        link.setTitleColor(.secondaryLabel, for: .normal)
        link.addTarget(self, action: #selector(openExternal), for: .touchUpInside)
        for item: UIView in [artwork, heading, detail, card, primary, secondary, link] { stack.addArrangedSubview(item) }
        stack.setCustomSpacing(24, after: card)
        stack.setCustomSpacing(3, after: primary)
        isHidden = true
    }

    required init?(coder: NSCoder) { return nil }
    @objc private func openExternal() { external?() }
    @objc private func activate() { action?() }
    @objc private func checkAgain() { retry?() }

    func display(image: UIImage?, title: String, subtitle: String, rows: [(String, String)], button: String, alternative: String?, openLink: String? = nil) {
        link.isHidden = openLink == nil
        link.setTitle(openLink, for: .normal)
        if heading.text != title { contentOffset = .zero }
        artwork.image = image
        heading.text = title
        detail.text = subtitle
        detail.isHidden = subtitle.isEmpty
        primary.setTitle(button, for: .normal)
        secondary.isHidden = alternative == nil
        secondary.setTitle(alternative, for: .normal)
        for row in card.arrangedSubviews { row.removeFromSuperview() }
        card.isHidden = rows.isEmpty
        for (symbol, text) in rows {
            let item = UIStackView()
            item.alignment = .top
            item.spacing = 12
            let icon = UIImageView(image: UIImage(systemName: symbol))
            icon.tintColor = UIColor(red: 0.37, green: 0.69, blue: 1, alpha: 1)
            icon.contentMode = .scaleAspectFit
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            label.text = text
            item.addArrangedSubview(icon)
            item.addArrangedSubview(label)
            card.addArrangedSubview(item)
        }
        isHidden = false
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40 else { return }
        let width = min(396, bounds.width - 40)
        let size = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let y = max(10, (bounds.height - size.height) / 2)
        stack.frame = CGRect(x: (bounds.width - width) / 2, y: y, width: width, height: size.height)
        stack.layoutIfNeeded()
        let content = CGSize(width: bounds.width, height: ceil(stack.frame.maxY + 10))
        if contentSize != content { contentSize = content }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = primary.bounds
        CATransaction.commit()
    }
}

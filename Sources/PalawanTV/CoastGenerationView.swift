import UIKit

/// The encoder's opening frame remains on screen until the video layer can display it.
final class CoastGenerationView: UIView {
    private let preview = UIImageView()
    private let shade = CAGradientLayer()
    private let title = UILabel()
    private let progress = UIProgressView(progressViewStyle: .default)
    private let ivory = UIColor(red: 1, green: 0.98, blue: 0.92, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.025, green: 0.075, blue: 0.083, alpha: 1)
        isUserInteractionEnabled = false
        preview.contentMode = .scaleAspectFill
        preview.clipsToBounds = true
        addSubview(preview)
        let ink = UIColor(red: 0.01, green: 0.065, blue: 0.075, alpha: 1)
        shade.colors = [ink.withAlphaComponent(0).cgColor, ink.withAlphaComponent(0.70).cgColor,
                        ink.withAlphaComponent(0.92).cgColor]
        shade.locations = [0, 0.76, 1]
        layer.addSublayer(shade)
        title.text = "Generating the coast"
        title.textColor = ivory
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.7
        addSubview(title)
        progress.progressTintColor = ivory
        progress.trackTintColor = ivory.withAlphaComponent(0.33)
        addSubview(progress)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        preview.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: h * 0.48, width: w, height: h * 0.52)
        CATransaction.commit()
        let left = max(safeAreaInsets.left, w * 0.07)
        let bottom = max(safeAreaInsets.bottom, h * 0.085)
        let size = max(20, h * 0.061)
        let base = UIFont.systemFont(ofSize: size, weight: .medium)
        title.font = base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
        let ruleY = h - bottom
        title.frame = CGRect(x: left, y: ruleY - size * 1.55, width: w - 2 * left, height: size * 1.3)
        progress.frame = CGRect(x: left, y: ruleY, width: w * 0.145, height: max(2, h * 0.0025))
    }

    func show(_ frame: CGImage) {
        preview.image = UIImage(cgImage: frame)
    }

    func setProgress(_ fraction: Float) {
        progress.setProgress(fraction, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func reset() {
        removeFromSuperview()
        preview.image = nil
        progress.setProgress(0, animated: false)
    }
}

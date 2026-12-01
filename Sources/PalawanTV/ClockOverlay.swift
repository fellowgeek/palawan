import UIKit

enum ClockPreference {
    static let showTime = "coastShowsTime"
    static let showDate = "coastShowsDate"
    static let use24Hours = "coastUses24Hours"
}

extension UIFont {
    static func coastSerif(size: CGFloat, weight: Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
    }
}

final class ClockOverlay: UIView {
    private let time = UILabel(), date = UILabel()
    private let shade = CAGradientLayer()
    private var timer: Timer?
    var showingCoast = false { didSet { refresh() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        shade.type = .radial
        shade.startPoint = CGPoint(x: 1, y: 0)
        shade.endPoint = CGPoint(x: 0, y: 1)
        let ink = UIColor(red: 0.015, green: 0.05, blue: 0.065, alpha: 1)
        shade.colors = [ink.withAlphaComponent(0.79).cgColor, ink.withAlphaComponent(0.52).cgColor,
                        ink.withAlphaComponent(0).cgColor]
        shade.locations = [0, 0.48, 1]
        layer.addSublayer(shade)
        time.accessibilityIdentifier = "coast.time"
        date.accessibilityIdentifier = "coast.date"
        for label in [time, date] {
            label.textColor = UIColor(red: 1, green: 0.98, blue: 0.92, alpha: 1)
            label.textAlignment = .right
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.65
            label.shadowColor = UIColor.black.withAlphaComponent(0.40)
            label.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(label)
        }
        for event in [UIApplication.significantTimeChangeNotification, NSNotification.Name.NSSystemTimeZoneDidChange,
                      NSLocale.currentLocaleDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: event, object: nil)
        }
    }

    required init?(coder: NSCoder) { nil }

    @objc func refresh() {
        timer?.invalidate()
        timer = nil
        let defaults = UserDefaults.standard
        time.isHidden = !defaults.bool(forKey: ClockPreference.showTime)
        date.isHidden = !defaults.bool(forKey: ClockPreference.showDate)
        isHidden = !showingCoast || (time.isHidden && date.isHidden)
        guard !isHidden else { return }
        let now = Date()
        if !time.isHidden {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = .autoupdatingCurrent
            format.dateFormat = defaults.bool(forKey: ClockPreference.use24Hours) ? "HH:mm" : "h:mm a"
            time.text = format.string(from: now)
        }
        if !date.isHidden {
            let format = DateFormatter()
            format.locale = .autoupdatingCurrent
            format.timeZone = .autoupdatingCurrent
            format.setLocalizedDateFormatFromTemplate("EEEE MMMM d")
            date.text = format.string(from: now)
        }
        setNeedsLayout()
        let boundary: Calendar.Component = time.isHidden ? .day : .minute
        guard let next = Calendar.autoupdatingCurrent.dateInterval(of: boundary, for: now)?.end else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let top = max(h * 0.065, safeAreaInsets.top)
        let right = w - max(w * 0.067, safeAreaInsets.right)
        let width = w * 0.42
        time.font = .coastSerif(size: h * 0.067, weight: .medium)
        date.font = .coastSerif(size: h * (time.isHidden ? 0.041 : 0.030), weight: .regular)
        time.frame = CGRect(x: right - width, y: top, width: width, height: time.font.lineHeight)
        let dateY = time.isHidden ? top : time.frame.maxY + h * 0.001
        date.frame = CGRect(x: right - width, y: dateY, width: width, height: date.font.lineHeight * 1.15)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: w * 0.54, y: 0, width: w * 0.46, height: (date.isHidden ? time.frame.maxY : date.frame.maxY) + h * 0.16)
        CATransaction.commit()
    }

    deinit { timer?.invalidate() }
}

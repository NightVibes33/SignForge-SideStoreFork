//
//  PillButton.swift
//  AltStore
//
//  Created by Riley Testut on 7/15/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

extension PillButton
{
    static let minimumSize = CGSize(width: 77, height: 35)
    static let contentInsets = NSDirectionalEdgeInsets(top: 10.5, leading: 14, bottom: 10.5, trailing: 14)
}

extension PillButton
{
    enum Style
    {
        case pill
        case custom
    }

    enum DisplayState
    {
        case active(title: String, daysRemaining: Int)
        case crossSigned(title: String, daysRemaining: Int)
        case expired
        case revoked
    }
}

class PillButton: UIButton
{
    override var accessibilityValue: String? {
        get {
            guard self.progress != nil else { return super.accessibilityValue }
            return self.progressView.accessibilityValue
        }
        set { super.accessibilityValue = newValue }
    }
    
    var progress: Progress? {
        didSet {
            self.progressView.progress = Float(self.progress?.fractionCompleted ?? 0)
            self.progressView.observedProgress = self.progress
            
            let isUserInteractionEnabled = self.isUserInteractionEnabled
            self.isIndicatingActivity = (self.progress != nil)
            if self.progress != nil
            {
                self.isUserInteractionEnabled = isUserInteractionEnabled
            }
            
            self.update()
        }
    }
    
    var progressTintColor: UIColor? {
        didSet {
            self.update()
        }
    }
    
    var borderColor: UIColor? {
        didSet {
            self.update()
        }
    }
    
    var borderWidth: CGFloat = 0 {
        didSet {
            self.update()
        }
    }
    
    var countdownDate: Date? {
        didSet {
            self.isEnabled = (self.countdownDate == nil)
            self.displayLink.isPaused = (self.countdownDate == nil)
            
            if self.countdownDate == nil
            {
                self.setTitle(nil, for: .disabled)
            }
        }
    }
    
    override var isIndicatingActivity: Bool {
        didSet {
            self.update()
        }
    }

    var style: Style = .pill {
        didSet {
            guard self.style != oldValue else { return }
            
            if self.style == .custom
            {
                // Reset insets for custom style.
                let size = self.fontSize ?? self.storyboardFontSize ?? 14
                let font = UIFont.boldSystemFont(ofSize: size)
                var config = self.configuration ?? UIButton.Configuration.plain()
                config.titleLineBreakMode = .byClipping
                config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8)
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] incoming in
                    var outgoing = incoming
                    outgoing.font = font
                    if let self = self {
                        outgoing.foregroundColor = (self.progress == nil && !self.isIndicatingActivity) ? self.readableTitleColor : UIColor.clear
                    }
                    return outgoing
                }
                self.configuration = config
            }
            
            self.update()
        }
    }

    override var intrinsicContentSize: CGSize {
        var size = super.intrinsicContentSize
        switch self.style {
        case .pill:
            size.width = max(size.width, PillButton.minimumSize.width)
            size.height = max(size.height, PillButton.minimumSize.height)
            if self.usesCompactNavigationAppearance { size.height = self.compactNavigationHeight }
        case .custom:
            break
        }
        return size
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize
    {
        var size = super.sizeThatFits(size)
        
        switch self.style 
        {
        case .pill:
            size.width = max(size.width, PillButton.minimumSize.width)
            size.height = max(size.height, PillButton.minimumSize.height)
            if self.usesCompactNavigationAppearance { size.height = self.compactNavigationHeight }
            
        case .custom: break
        }
        
        return size
    }
    
    var fontSize: CGFloat? {
        didSet {
            self.update()
        }
    }
    
    private var storyboardFontSize: CGFloat?
    private var usesCompactNavigationAppearance = false
    private var compactNavigationHeightConstraint: NSLayoutConstraint?
    private var compactNavigationHeight: CGFloat {
        let font = UIFont.boldSystemFont(ofSize: self.fontSize ?? self.storyboardFontSize ?? 14)
        return max(Self.minimumSize.height, ceil(font.lineHeight + Self.contentInsets.top + Self.contentInsets.bottom))
    }

    private let progressView = UIProgressView(progressViewStyle: .default)
    
    private lazy var displayLink: CADisplayLink = {
        let displayLink = CADisplayLink(target: self, selector: #selector(PillButton.updateCountdown))
        displayLink.preferredFramesPerSecond = 15
        displayLink.isPaused = true
        displayLink.add(to: .main, forMode: .common)
        return displayLink
    }()
    
    private let dateComponentsFormatter: DateComponentsFormatter = {
        let dateComponentsFormatter = DateComponentsFormatter()
        dateComponentsFormatter.zeroFormattingBehavior = [.pad]
        dateComponentsFormatter.collapsesLargestUnit = false
        return dateComponentsFormatter
    }()
    
    deinit
    {
        self.displayLink.remove(from: .main, forMode: RunLoop.Mode.default)
    }
    
    override init(frame: CGRect)
    {
        super.init(frame: frame)
        
        self.initialize()
    }
    
    required init?(coder: NSCoder)
    {
        super.init(coder: coder)
    }
    
    override func awakeFromNib()
    {
        super.awakeFromNib()
        self.storyboardFontSize = self.titleLabel?.font.pointSize
        self.initialize()
    }
    
    private func initialize()
    {
        self.layer.masksToBounds = true
        self.accessibilityTraits.formUnion([.updatesFrequently, .button])
        
        self.activityIndicatorView.style = .medium
        self.activityIndicatorView.color = .themeText
        self.activityIndicatorView.isUserInteractionEnabled = false
        
        NotificationCenter.default.addObserver(self, selector: #selector(paletteChanged(_:)), name: ThemeManager.themeDidChangeNotification, object: nil)
        self.progressView.progress = 0
        self.progressView.trackImage = UIImage()
        self.progressView.isUserInteractionEnabled = false
        self.addSubview(self.progressView)
        
        self.update()
    }
    
    override func layoutSubviews()
    {
        super.layoutSubviews()

        if self.usesCompactNavigationAppearance
        {
            let layout = CompactPillLayout(size: self.bounds.size,
                                           trackHeight: self.progressView.bounds.height,
                                           preferredTrackHeight: self.progressView.intrinsicContentSize.height)
            // Keep the progress layer and the native capsule clipped as the
            // collapsed navigation item is resized or animated in and out.
            self.layer.masksToBounds = true
            self.layer.cornerCurve = .continuous
            self.layer.cornerRadius = layout.cornerRadius
            self.progressView.transform = .identity
            self.progressView.bounds.size = CGSize(width: layout.width, height: layout.trackHeight)
            self.progressView.transform = CGAffineTransform(scaleX: 1, y: layout.progressScale)
            self.progressView.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
            return
        }
        
        self.progressView.bounds.size.width = self.bounds.width
        
        let scale = self.bounds.height / self.progressView.bounds.height
        
        self.progressView.transform = CGAffineTransform.identity.scaledBy(x: 1, y: scale)
        self.progressView.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        
        self.layer.cornerRadius = self.bounds.midY
    }
    
    override func tintColorDidChange()
    {
        super.tintColorDidChange()
        
        self.update()
    }
}

extension PillButton {
    /// A compact bar item owns one native UIButton capsule. On iOS 26+, the
    /// navigation bar would otherwise put another shared glass capsule behind
    /// the custom view. Keep the nearby system heart/button backgrounds native.
    func makeNavigationBarItem(customView: UIView? = nil) -> UIBarButtonItem {
        if !self.usesCompactNavigationAppearance {
            self.usesCompactNavigationAppearance = true
            self.layer.masksToBounds = true
            self.update()
            let height = self.heightAnchor.constraint(equalToConstant: self.compactNavigationHeight)
            // Stay stable in the scroll animator. Allow a truly compact system
            // navigation bar (for example landscape) to impose its required limit.
            height.priority = UILayoutPriority(rawValue: 999)
            height.isActive = true
            self.compactNavigationHeightConstraint = height
            self.invalidateIntrinsicContentSize()
            self.setNeedsLayout()
        }

        let item = UIBarButtonItem(customView: customView ?? self)
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            item.sharesBackground = false
            item.hidesSharedBackground = true
        }
        #endif
        return item
    }

    func configure(for installedApp: InstalledApp) {
        let currentDate = Date()
        let expirationDate = installedApp.expirationDate
        let isExpired = currentDate > expirationDate
        
        // verboseLog("[PillButton] configure for app '\(installedApp.name)': status=\(installedApp.certificateStatus), certSerial=\(installedApp.certificateSerialNumber ?? "nil"), isExpired=\(isExpired)")
        
        if installedApp.certificateStatus == .revoked {
            self.setDisplayState(.revoked)
        } else if isExpired || installedApp.certificateStatus == .expired {
            self.setDisplayState(.expired)
        } else {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .full
            formatter.allowedUnits = [.day, .hour, .minute]
            formatter.maximumUnitCount = 1
            let title = formatter.string(from: currentDate, to: expirationDate) ?? ""
            let days = Calendar.current.dateComponents([.day], from: currentDate, to: expirationDate).day ?? 0
            
            if case .valid(let isCrossSigned) = installedApp.certificateStatus, isCrossSigned {
                self.setDisplayState(.crossSigned(title: title, daysRemaining: days))
            } else {
                self.setDisplayState(.active(title: title, daysRemaining: days))
            }
        }
    }

    func resetDisplayState() {
        // verboseLog("[PillButton] resetDisplayState called")
        self.countdownDate = nil
        self.borderColor = nil
        self.borderWidth = 0
        self.progress = nil
        self.setTitle(nil, for: .normal)
        self.update()
    }

    func setDisplayState(_ state: DisplayState) {
        // verboseLog("[PillButton] setDisplayState called: \(state)")
        switch state {
        case .revoked:
            self.countdownDate = nil
            self.tintColor = .refreshRed
            self.borderColor = nil
            self.borderWidth = 0
            self.setTitle(NSLocalizedString("REVOKED", comment: ""), for: .normal)
            
        case .expired:
            self.countdownDate = nil
            self.tintColor = .refreshRed
            self.borderColor = nil
            self.borderWidth = 0
            self.setTitle(NSLocalizedString("EXPIRED", comment: ""), for: .normal)
            
        case .active(let title, let daysRemaining):
            self.setTitle(title.uppercased(), for: .normal)
            self.borderColor = nil
            self.borderWidth = 0
            
            switch daysRemaining {
            case 2...3: self.tintColor = .refreshOrange
            case 4...5: self.tintColor = .refreshYellow
            case 6...: self.tintColor = .themeHealthyExpiry
            default: self.tintColor = .refreshRed
            }
            
        case .crossSigned(let title, let daysRemaining):
            self.setTitle(title.uppercased(), for: .normal)
            self.borderColor = .systemBlue
            self.borderWidth = 2.0
            
            switch daysRemaining {
            case 2...3: self.tintColor = .refreshOrange
            case 4...5: self.tintColor = .refreshYellow
            case 6...: self.tintColor = .themeHealthyExpiry
            default: self.tintColor = .refreshRed
            }
        }
        self.update()
    }
}

private extension PillButton
{
    var readableTitleColor: UIColor {
        let background = self.tintColor ?? .themePrimary
        return UIColor { traits in UIColor.themeLegibleForeground(on: background, traits: traits) }
    }

    @objc func paletteChanged(_ notification: Notification) { self.update() }

    func update()
    {
        let active = self.progress != nil || self.isIndicatingActivity
        let fillColor = active ? self.tintColor.withAlphaComponent(0.15) : self.tintColor

        if self.usesCompactNavigationAppearance {
            self.compactNavigationHeightConstraint?.constant = self.compactNavigationHeight
        }

        if !active
        {
            self.setTitleColor(self.readableTitleColor, for: .normal)
            if self.usesCompactNavigationAppearance {
                self.setTitleColor(self.readableTitleColor, for: .disabled)
            }
            self.backgroundColor = self.usesCompactNavigationAppearance ? .clear : fillColor
            self.progressView.progressTintColor = self.progressTintColor ?? self.tintColor
            self.layer.borderColor = self.borderColor?.resolvedColor(with: self.traitCollection).cgColor
            self.layer.borderWidth = self.borderWidth
        }
        else
        {
            self.setTitleColor(.clear, for: .normal)
            self.setTitleColor(.clear, for: .disabled)
            self.backgroundColor = self.usesCompactNavigationAppearance ? .clear : fillColor
            self.progressView.progressTintColor = self.progressTintColor ?? self.tintColor
            self.layer.borderColor = nil
            self.layer.borderWidth = 0
        }
        
        // Update font after init because the original titleLabel is replaced.
        let size = self.fontSize ?? self.storyboardFontSize ?? 14
        let font = UIFont.boldSystemFont(ofSize: size)
        self.titleLabel?.font = font
        self.titleLabel?.adjustsFontSizeToFitWidth = false
        self.titleLabel?.numberOfLines = 1
        self.titleLabel?.lineBreakMode = .byClipping
        
        switch self.style
        {
        case .custom: break // Don't update insets in case client has updated them.
        case .pill:
            var config = self.configuration ?? UIButton.Configuration.plain()
            config.cornerStyle = .capsule
            if self.usesCompactNavigationAppearance {
                // A UIView background can become a rectangular tint overlay
                // when UIKit snapshots this custom bar item. Draw the fill
                // through the native button's capsule configuration instead.
                config.background = .clear()
                config.background.backgroundColor = fillColor
            }
            config.titleLineBreakMode = .byClipping
            config.contentInsets = NSDirectionalEdgeInsets(
                top: Self.contentInsets.top,
                leading: Self.contentInsets.leading,
                bottom: Self.contentInsets.bottom,
                trailing: Self.contentInsets.trailing
            )
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak self] incoming in
                var outgoing = incoming
                outgoing.font = font
                if let self = self {
                    outgoing.foregroundColor = (self.progress == nil && !self.isIndicatingActivity) ? self.readableTitleColor : UIColor.clear
                }
                return outgoing
            }
            self.configuration = config
            self.layer.cornerRadius = self.bounds.height / 2
        }
    }
    

    @objc func updateCountdown()
    {
        guard let endDate = self.countdownDate else { return }
        
        let startDate = Date()
        
        let interval = endDate.timeIntervalSince(startDate)
        guard interval > 0 else {
            self.isEnabled = true
            return
        }
        
        let text: String?
        
        if interval < (1 * 60 * 60)
        {
            self.dateComponentsFormatter.unitsStyle = .positional
            self.dateComponentsFormatter.allowedUnits = [.minute, .second]
            
            text = self.dateComponentsFormatter.string(from: startDate, to: endDate)
        }
        else if interval < (2 * 24 * 60 * 60)
        {
            self.dateComponentsFormatter.unitsStyle = .positional
            self.dateComponentsFormatter.allowedUnits = [.hour, .minute, .second]
            
            text = self.dateComponentsFormatter.string(from: startDate, to: endDate)
        }
        else
        {
            self.dateComponentsFormatter.unitsStyle = .full
            self.dateComponentsFormatter.allowedUnits = [.day]
            
            let numberOfDays = endDate.numberOfCalendarDays(since: startDate)
            text = String(format: NSLocalizedString("%@ DAYS", comment: ""), NSNumber(value: numberOfDays))
        }
        
        if let text = text
        {            
            UIView.performWithoutAnimation {
                self.isEnabled = false
                self.setTitle(text, for: .disabled)
                self.layoutIfNeeded()
            }
        }
        else
        {
            self.isEnabled = true
        }
    }
}

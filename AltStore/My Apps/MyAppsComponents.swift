//
//  MyAppsComponents.swift
//  AltStore
//
//  Created by Riley Testut on 7/17/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

/// Repeated static cards use at most one cached blur effect, never a native
/// glass rendering surface per cell. The original nib effect is restored when
/// returning to System, including after Opaque or Reduce Transparency.
@MainActor
final class MyAppsCardMaterial {
    private var originalEffect: UIVisualEffect?
    private var appliedStyle: ThemeGlassStyle?
    private var appliedOpaque = false

    func apply(to view: UIVisualEffectView, configuration: ThemeConfiguration) {
        let style = configuration.glassStyle
        let opaque = SideStoreChrome.usesOpaqueMaterial
        if appliedStyle == nil {
            originalEffect = view.effect
            // Do not even reassign the original nib effect on the first
            // unchanged System presentation.
            if style == .system && !opaque {
                appliedStyle = style
                appliedOpaque = false
                return
            }
        }
        guard appliedStyle != style || appliedOpaque != opaque else { return }
        appliedStyle = style
        appliedOpaque = opaque

        if opaque {
            view.effect = nil
        } else if style == .system {
            view.effect = originalEffect
        } else {
            view.effect = UIBlurEffect(style: SideStoreChrome.materialBlurStyle(system: .regular))
        }
    }
}

final class InstalledAppCollectionViewCell: UICollectionViewCell
{
    var bundleIdentifier: String?
    private var publisherTint: UIColor?
    private var inactive = false

    func configureTheme(publisherTint: UIColor?, inactive: Bool) {
        self.publisherTint = publisherTint
        self.inactive = inactive
        refreshTheme()
    }

    func refreshTheme() {
        let custom = !ThemeManager.shared.configuration.isClassicAppearance
        tintColor = inactive
            ? (custom ? .themeSecondaryText : .gray)
            : (custom ? .themePrimary : (publisherTint ?? .altPrimary))
        // Active pills communicate certificate/expiry state; never override their tint.
        if inactive {
            bannerView.button.tintColor = custom ? .themeSecondary : (publisherTint ?? .altPrimary)
        }
    }
    private(set) var deactivateBadge: UIView?
    
    @IBOutlet var bannerView: AppBannerView!
    
    override func awakeFromNib()
    {
        super.awakeFromNib()
        
        self.contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.contentView.preservesSuperviewLayoutMargins = true
        
        let deactivateBadge = UIView()
        deactivateBadge.translatesAutoresizingMaskIntoConstraints = false
        deactivateBadge.isHidden = true
        self.addSubview(deactivateBadge)
        
        // Solid background to make the X opaque white.
        let backgroundView = UIView()
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.backgroundColor = .white
        deactivateBadge.addSubview(backgroundView)
                    
        let badgeView = UIImageView(image: UIImage(systemName: "xmark.circle.fill"))
        badgeView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(scale: .large)
        badgeView.tintColor = .systemRed
        deactivateBadge.addSubview(badgeView, pinningEdgesWith: .zero)
        
        NSLayoutConstraint.activate([
            deactivateBadge.centerXAnchor.constraint(equalTo: self.bannerView.iconImageView.trailingAnchor),
            deactivateBadge.centerYAnchor.constraint(equalTo: self.bannerView.iconImageView.topAnchor),
            
            backgroundView.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            backgroundView.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),
            backgroundView.widthAnchor.constraint(equalTo: badgeView.widthAnchor, multiplier: 0.5),
            backgroundView.heightAnchor.constraint(equalTo: badgeView.heightAnchor, multiplier: 0.5)
        ])
        
        self.deactivateBadge = deactivateBadge
    }
    
    override func prepareForReuse() {
        super.prepareForReuse()
        self.bannerView?.button?.resetDisplayState()
    }
}

final class InstalledAppsCollectionFooterView: UICollectionReusableView
{
    @IBOutlet var textLabel: UILabel!
    @IBOutlet var button: UIButton!
    
    func refreshTheme() {
        textLabel.textColor = .themeSecondaryText
        button.tintColor = .themePrimary
    }

    /// The footer content is centered on the full-width footer, which sits partly under the sidebar.
    /// Shift it to the middle of the visible area instead.
    func applyCenterOffset(from referenceView: UIView)
    {
        let offset = (referenceView.layoutMargins.left - referenceView.layoutMargins.right) / 2
        for subview in self.subviews
        {
            subview.transform = CGAffineTransform(translationX: offset, y: 0)
        }
    }
}

final class NoUpdatesCollectionViewCell: UICollectionViewCell
{
    @IBOutlet var blurView: UIVisualEffectView!
    @IBOutlet var textLabel: UILabel!
    @IBOutlet var button: UIButton!
    private let cardMaterial = MyAppsCardMaterial()
    
    override func awakeFromNib()
    {
        super.awakeFromNib()
        
        self.contentView.preservesSuperviewLayoutMargins = true
        
        let font = self.textLabel.font ?? UIFont.systemFont(ofSize: 17)
        let configuration = UIImage.SymbolConfiguration(font: font)
        let image = UIImage(systemName: "ellipsis.circle", withConfiguration: configuration)
        
        self.button.setTitle("", for: .normal)
        self.button.setImage(image, for: .normal)
        #if !os(tvOS)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceTransparencyChanged(_:)),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        #endif
    }

    #if !os(tvOS)
    @objc private func reduceTransparencyChanged(_ notification: Notification) {
        guard window != nil else { return }
        refreshTheme()
    }
    #endif

    func refreshTheme() {
        let config = ThemeManager.shared.configuration
        cardMaterial.apply(to: blurView, configuration: config)
        if config.isClassicAppearance && config.glassStyle == .system && !SideStoreChrome.usesOpaqueMaterial {
            blurView.backgroundColor = .altPrimary
            blurView.contentView.backgroundColor = UIColor(resource: .blurTint)
        } else {
            blurView.backgroundColor = nil
            blurView.contentView.backgroundColor = UIColor.themeCard.withAlphaComponent(SideStoreChrome.materialTintOpacity)
        }
        // Color classification ignores the material style itself.
        textLabel.textColor = config.isClassicAppearance ? .altPrimary : .themeText
        button.tintColor = .themeSecondary
    }
}

final class UpdatesCollectionHeaderView: UICollectionReusableView
{
    let button = PillButton(type: .system)
    
    override init(frame: CGRect)
    {
        super.init(frame: frame)
        
        self.button.translatesAutoresizingMaskIntoConstraints = false
        self.button.setTitle(">", for: .normal)
        self.addSubview(self.button)
        
        NSLayoutConstraint.activate([self.button.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -20),
                                     self.button.topAnchor.constraint(equalTo: self.topAnchor),
                                     self.button.widthAnchor.constraint(equalToConstant: 50),
                                     self.button.heightAnchor.constraint(equalToConstant: 26)])
    }
    
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

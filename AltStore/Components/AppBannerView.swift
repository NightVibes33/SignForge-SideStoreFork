//
//  AppBannerView.swift
//  AltStore
//
//  Created by Riley Testut on 8/29/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

import Nuke

extension AppBannerView
{
    static let standardHeight = 88.0
    
    enum Style
    {
        case app
        case source
    }
    
    enum AppAction
    {
        case install
        case open
        case update
        case custom(String)
    }
}

class AppBannerView: NibView
{
    override var accessibilityLabel: String? {
        get { return self.accessibilityView?.accessibilityLabel }
        set { self.accessibilityView?.accessibilityLabel = newValue }
    }
    
    override open var accessibilityAttributedLabel: NSAttributedString? {
        get { return self.accessibilityView?.accessibilityAttributedLabel }
        set { self.accessibilityView?.accessibilityAttributedLabel = newValue }
    }
    
    override var accessibilityValue: String? {
        get { return self.accessibilityView?.accessibilityValue }
        set { self.accessibilityView?.accessibilityValue = newValue }
    }
    
    override open var accessibilityAttributedValue: NSAttributedString? {
        get { return self.accessibilityView?.accessibilityAttributedValue }
        set { self.accessibilityView?.accessibilityAttributedValue = newValue }
    }
    
    override open var accessibilityTraits: UIAccessibilityTraits {
        get { return self.accessibilityView?.accessibilityTraits ?? [] }
        set { self.accessibilityView?.accessibilityTraits = newValue }
    }
    
    var style: Style = .app {
        didSet { if oldValue != style { update() } }
    }
    
    private let sourceIconRequest = ReusableArtworkRequest()
    private var representedSourceIconURL: URL?
    private var materialSignature: SideStoreChrome.MaterialSignature?

    // A value snapshot, not a retained Core Data object or an index path. The
    // collection view may reuse this banner for another app before the next tap.
    private var favoriteRecord: FavoriteRecord?
    private var favoriteButton: UIButton?
    var favoriteStateDidChange: ((_ available: Bool, _ selected: Bool, _ label: String?) -> Void)?
    
    @IBOutlet var titleLabel: UILabel!
    @IBOutlet var subtitleLabel: UILabel!
    @IBOutlet var iconImageView: AppIconImageView!
    @IBOutlet var button: PillButton!
    @IBOutlet var buttonLabel: UILabel!
    @IBOutlet var betaBadgeView: UIView!
    @IBOutlet var sourceIconImageView: AppIconImageView!
    
    @IBOutlet var backgroundEffectView: UIVisualEffectView!
    
    @IBOutlet private var vibrancyView: UIVisualEffectView!
    @IBOutlet private var stackView: UIStackView!
    @IBOutlet private var accessibilityView: UIView!
    
    @IBOutlet private var iconImageViewHeightConstraint: NSLayoutConstraint!
    
    override init(frame: CGRect)
    {
        super.init(frame: frame)
        
        self.initialize()
    }
    
    required init?(coder: NSCoder)
    {
        super.init(coder: coder)
        
        self.initialize()
    }
    
    private func initialize()
    {
        self.accessibilityView.accessibilityTraits.formUnion(.button)
        
        self.isAccessibilityElement = false
        self.accessibilityElements = [self.accessibilityView, self.button].compactMap { $0 }
        
        NotificationCenter.default.addObserver(self, selector: #selector(catalogThemeChanged(_:)), name: ThemeManager.themeDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(catalogThemeChanged(_:)), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        self.update()
        self.betaBadgeView.isHidden = true
        
        self.sourceIconImageView.style = .circular
        self.sourceIconImageView.isHidden = true
        
        self.layoutMargins = self.stackView.layoutMargins
        self.insetsLayoutMarginsFromSafeArea = false
        
        self.stackView.isLayoutMarginsRelativeArrangement = true
        self.stackView.preservesSuperviewLayoutMargins = true
    }
    
    override func tintColorDidChange()
    {
        super.tintColorDidChange()
        
        self.applyCatalogTheme()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window != nil { applyCatalogTheme() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle ||
           previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast {
            applyCatalogTheme()
        }
    }

    // A palette/material edit repaints visible outlets only. Offscreen reused
    // banners catch up when attached; no app lookup, image request, or layout reset.
    @objc private func catalogThemeChanged(_ notification: Notification) {
        if self.window != nil { applyCatalogTheme() }
    }

    private func applyCatalogTheme() {
        guard titleLabel != nil, subtitleLabel != nil, buttonLabel != nil,
              backgroundEffectView != nil, vibrancyView != nil else { return }
        self.titleLabel.textColor = .themeText
        self.subtitleLabel.textColor = .themeSecondaryText
        self.buttonLabel.textColor = .themeSecondaryText
        // Keep the material behind the text, never on the glyphs themselves.
        if self.vibrancyView.effect != nil { self.vibrancyView.effect = nil }
        #if os(iOS)
        let systemBlur: UIBlurEffect.Style = .systemChromeMaterial
        #else
        let systemBlur: UIBlurEffect.Style = .regular
        #endif
        // Banners can repeat hundreds of times in a catalog. Use supported blur
        // variants / a solid palette instead of stacking a native glass per row.
        SideStoreChrome.applyMaterial(to: self.backgroundEffectView, signature: &self.materialSignature,
                                     systemBlur: systemBlur, systemBackplate: .themeBackground)
    }
}

extension AppBannerView
{
    func configure(for app: AppProtocol, action: AppAction? = nil, showSourceIcon: Bool = true, showsFavorite: Bool = false)
    {
        struct AppValues
        {
            var name: String
            var developerName: String? = nil
            var isBeta: Bool = false
            
            init(app: AppProtocol)
            {
                self.name = app.name
                                
                guard let storeApp = (app as? StoreApp) ?? (app as? InstalledApp)?.storeApp else { return }
                self.developerName = storeApp.developerName

                // Determine the beta badge using a fallback chain:
                // 1. For installed apps: use the persisted releaseTrack (the track it was installed from)
                // 2. For store apps / update banners: use latestSupportedVersion.channel
                // 3. If neither is available, assume stable (no badge)
                let track: ReleaseTrackType?
                if let installedApp = app as? InstalledApp {
                    if let persistedTrack = installedApp.releaseTrack?.type {
                        track = persistedTrack
                    } else {
                        track = ReleaseTrackType.from(version: installedApp.version)
                    }
                } else {
                    track = storeApp.latestSupportedVersion?.channel
                }

                if let track, ReleaseTrackType.betaTracks.contains(track)
                {
                    self.name = String(format: NSLocalizedString("%@ beta", comment: ""), app.name)
                    self.isBeta = true
                }
            }
        }
        
        self.style = .app

        let values = AppValues(app: app)
        self.titleLabel.text = app.name // Don't use values.name since that already includes "beta".
        self.betaBadgeView.isHidden = !values.isBeta

        if let developerName = values.developerName
        {
            self.subtitleLabel.text = developerName
            self.accessibilityLabel = String(format: NSLocalizedString("%@ by %@", comment: ""), values.name, developerName)
        }
        else
        {
            self.subtitleLabel.text = NSLocalizedString("Sideloaded", comment: "")
            self.accessibilityLabel = values.name
        }
        self.buttonLabel.isHidden = true
        
        self.configureSourceIcon(for: showSourceIcon ? app.storeApp?.source : nil)

        // User-specific state is opt-in for catalog screens; installed-app and
        // source management banners retain their existing layout.
        if showsFavorite, let storeApp = app.storeApp
        {
            self.configureFavorite(for: FavoriteRecord(storeApp: storeApp))
        }
        else
        {
            self.clearFavorite()
        }

        let buttonAction: AppAction
        
        if let action
        {
            buttonAction = action
        }
        else if let storeApp = app.storeApp
        {
            if let installedApp = storeApp.installedApp
            {
                // App is installed
                
                // if installedApp.isUpdateAvailable
                if installedApp.hasUpdate
                {
                    buttonAction = .update
                }
                else
                {
                    buttonAction = .open
                }
            }
            else
            {
                // App is not installed
                buttonAction = .install
            }
        }
        else
        {
            // App is not from a source, fall back to .open
            buttonAction = .open
        }
        
        UIView.performWithoutAnimation {
            if case .custom = buttonAction {} else {
                self.button.resetDisplayState()
            }
            
            switch buttonAction
            {
            case .open:
                let buttonTitle = NSLocalizedString("Open", comment: "")
                self.button.setTitle(buttonTitle.uppercased(), for: .normal)
                self.button.accessibilityLabel = String(format: NSLocalizedString("Open %@", comment: ""), values.name)
                self.button.accessibilityValue = buttonTitle
                
                self.button.countdownDate = nil
                
            case .update:
                let buttonTitle = NSLocalizedString("Update", comment: "")
                self.button.setTitle(buttonTitle.uppercased(), for: .normal)
                self.button.accessibilityLabel = String(format: NSLocalizedString("Update %@", comment: ""), values.name)
                self.button.accessibilityValue = buttonTitle
                
                self.button.countdownDate = nil
                
            case .custom(let buttonTitle):
                self.button.setTitle(buttonTitle, for: .normal)
                self.button.accessibilityLabel = buttonTitle
                self.button.accessibilityValue = buttonTitle
                
                self.button.countdownDate = nil
                
            case .install:
                if let storeApp = app.storeApp, storeApp.isPledgeRequired
                {
                    // Pledge required
                    
                    if storeApp.isPledged
                    {
                        let buttonTitle = NSLocalizedString("Install", comment: "")
                        self.button.setTitle(buttonTitle.uppercased(), for: .normal)
                        self.button.accessibilityLabel = String(format: NSLocalizedString("Install %@", comment: ""), app.name)
                        self.button.accessibilityValue = buttonTitle
                    }
                    else
                    {
                        let buttonTitle = NSLocalizedString("Pledge", comment: "")
                        self.button.setTitle(buttonTitle.uppercased(), for: .normal)
                        self.button.accessibilityLabel = buttonTitle
                        self.button.accessibilityValue = buttonTitle
                    }
                }
                else
                {
                    // Free app
                    
                    let buttonTitle = NSLocalizedString("Free", comment: "")
                    self.button.setTitle(buttonTitle.uppercased(), for: .normal)
                    self.button.accessibilityLabel = String(format: NSLocalizedString("Download %@", comment: ""), app.name)
                    self.button.accessibilityValue = buttonTitle
                }
                
                if let versionDate = app.storeApp?.latestSupportedVersion?.date, versionDate > Date()
                {
                    self.button.countdownDate = versionDate
                }
                else
                {
                    self.button.countdownDate = nil
                }
            }
            
            // Ensure PillButton is correct size before assigning progress.
            self.layoutIfNeeded()
        }
        
        if let progress = AppManager.shared.installationProgress(for: app), progress.fractionCompleted < 1.0
        {
            self.button.progress = progress
        }
        else
        {
            self.button.progress = nil
        }
    }
    
    func configure(for source: Source)
    {
        self.style = .source
        self.clearFavorite()
        self.configureSourceIcon(for: nil)
        self.betaBadgeView.isHidden = true
        
        let subtitle: String
        if let text = source.subtitle
        {
            subtitle = text
        }
        else if let scheme = source.sourceURL.scheme
        {
            subtitle = source.sourceURL.absoluteString.replacingOccurrences(of: scheme + "://", with: "")
        }
        else
        {
            subtitle = source.sourceURL.absoluteString
        }
        
        self.titleLabel.text = source.name
        self.subtitleLabel.text = subtitle
        
        let tintColor = source.effectiveTintColor ?? .altPrimary
        self.tintColor = tintColor
        
        let accessibilityLabel = source.name + "\n" + subtitle
        self.accessibilityLabel = accessibilityLabel
    }
}

extension AppBannerView
{
    /// No source queries, image requests or list reloads are performed here.
    func configureFavorite(for record: FavoriteRecord?)
    {
        self.favoriteRecord = record
        if record != nil, self.favoriteButton == nil
        {
            self.installFavoriteButton()
        }
        self.refreshFavoriteState()
    }

    func clearFavorite()
    {
        self.favoriteRecord = nil
        self.refreshFavoriteState()
    }

    /// Also used by the detail screen's collapsed navigation bar.
    @objc func toggleFavorite()
    {
        guard let record = self.favoriteRecord else { return }
        do
        {
            try FavoritesManager.shared.toggle(record)
            self.refreshFavoriteState()
        }
        catch
        {
            // The manager changes selection only after successfully persisting.
            // Keep the previous appearance if saving fails and show the error.
            self.refreshFavoriteState()
            var responder: UIResponder? = self
            while let current = responder
            {
                if let controller = current as? UIViewController
                {
                    let toast = ToastView(error: error)
                    toast.show(in: controller)
                    break
                }
                responder = current.next
            }
        }
    }

    private func installFavoriteButton()
    {
        let favorite = UIButton(type: .system)
        favorite.translatesAutoresizingMaskIntoConstraints = false
        favorite.tintColor = .themeSecondaryText
        favorite.isHidden = true
        favorite.accessibilityIdentifier = "FavoriteHeartButton"
        favorite.setImage(UIImage(systemName: "heart"), for: .normal)
        favorite.setImage(UIImage(systemName: "heart.fill"), for: .selected)
        favorite.setPreferredSymbolConfiguration(.init(pointSize: 20, weight: .semibold), forImageIn: .normal)
        favorite.setPreferredSymbolConfiguration(.init(pointSize: 20, weight: .semibold), forImageIn: .selected)
        favorite.addTarget(self, action: #selector(toggleFavorite), for: .primaryActionTriggered)

        self.stackView.addArrangedSubview(favorite)
        self.stackView.setCustomSpacing(4, after: self.button)
        // A hidden arranged subview receives a required width of zero.
        // Keep our tap-size width just below required to avoid a conflict.
        let width = favorite.widthAnchor.constraint(equalToConstant: 44)
        width.priority = UILayoutPriority(rawValue: 999)
        NSLayoutConstraint.activate([
            width,
            favorite.heightAnchor.constraint(equalToConstant: 44)
        ])

        self.favoriteButton = favorite
        NotificationCenter.default.addObserver(self, selector: #selector(favoritesChanged(_:)), name: FavoritesManager.changedNotification, object: nil)
    }

    @objc private func favoritesChanged(_ notification: Notification)
    {
        self.refreshFavoriteState()
    }

    private func refreshFavoriteState()
    {
        var accessibilityItems: [Any] = [self.accessibilityView, self.button].compactMap { $0 }
        guard let record = self.favoriteRecord, let favorite = self.favoriteButton else
        {
            self.favoriteButton?.isHidden = true
            self.favoriteButton?.isSelected = false
            self.favoriteButton?.accessibilityLabel = nil
            self.favoriteButton?.accessibilityTraits = [.button]
            self.accessibilityElements = accessibilityItems
            self.favoriteStateDidChange?(false, false, nil)
            return
        }

        let selected = FavoritesManager.shared.contains(record.id)
        let format = selected
            ? NSLocalizedString("Remove %@ from Favorites", comment: "Favorite app action")
            : NSLocalizedString("Add %@ to Favorites", comment: "Favorite app action")
        let label = String(format: format, record.name)
        favorite.isHidden = false
        favorite.isSelected = selected
        favorite.tintColor = selected ? .themePrimary : .themeSecondaryText
        favorite.accessibilityLabel = label
        favorite.accessibilityTraits = selected ? [.button, .selected] : [.button]
        accessibilityItems.append(favorite)
        self.accessibilityElements = accessibilityItems
        self.favoriteStateDidChange?(true, selected, label)
    }
}

private extension AppBannerView
{
    func configureSourceIcon(for source: Source?)
    {
        let url = source?.effectiveIconURL
        self.sourceIconImageView.isHidden = source == nil
        let placeholderColor = source?.effectiveTintColor?.adjustedForDisplay ?? .altPrimary
        // Reconfiguring an unchanged row must not restart a pending request.
        if let url, url == self.representedSourceIconURL
        {
            if self.sourceIconImageView.image == nil { self.sourceIconImageView.backgroundColor = placeholderColor }
            return
        }

        // This also invalidates an old completion when the replacement has no URL or is cached.
        self.sourceIconRequest.cancel()
        self.representedSourceIconURL = url
        self.sourceIconImageView.image = nil
        self.sourceIconImageView.backgroundColor = placeholderColor
        guard let url else { return }
        if let cached = ImagePipeline.shared.cache[url]
        {
            self.sourceIconImageView.image = cached.image
            self.sourceIconImageView.backgroundColor = .white
            return
        }
        self.sourceIconRequest.start(load: { try await ImagePipeline.shared.image(for: url) }) { [weak self] result in
            guard let self else { return }
            switch result
            {
            case .success(let image):
                self.sourceIconImageView.image = image
                self.sourceIconImageView.backgroundColor = .white
            case .failure:
                self.representedSourceIconURL = nil // Allow a later configuration to retry.
            }
        }
    }

    func update()
    {
        self.clipsToBounds = true
        self.layer.cornerRadius = 22
        
        self.applyCatalogTheme()
        
        switch self.style
        {
        case .app:
            self.directionalLayoutMargins.trailing = self.stackView.directionalLayoutMargins.trailing
            
            self.iconImageViewHeightConstraint.constant = 60
            self.iconImageView.style = .icon
            
            self.button.style = .pill
            
        case .source:
            self.directionalLayoutMargins.trailing = 20
            
            self.iconImageViewHeightConstraint.constant = 44
            self.iconImageView.style = .circular
            
            self.button.style = .custom
        }
    }
}

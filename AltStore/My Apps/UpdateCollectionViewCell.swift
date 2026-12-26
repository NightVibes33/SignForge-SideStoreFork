//
//  UpdateCollectionViewCell.swift
//  AltStore
//
//  Created by Riley Testut on 7/16/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

extension UpdateCollectionViewCell
{
    enum Mode
    {
        case collapsed
        case expanded
    }
}

@objc final class UpdateCollectionViewCell: UICollectionViewCell
{
    var bundleIdentifier: String?
    
    var mode: Mode = .expanded {
        didSet {
            switch self.mode {
            case .collapsed:
                self.versionDescriptionTextView.isCollapsed = true
            case .expanded:
                self.versionDescriptionTextView.isCollapsed = false
            }
            self.setNeedsLayout()
        }
    }
    
    @IBOutlet var bannerView: AppBannerView!
//    @IBOutlet var versionDescriptionTextView: CollapsingTextView!
    @IBOutlet var versionDescriptionTextView: CollapsingMarkdownView!
    
    @IBOutlet private var blurView: UIVisualEffectView!
    
    private var originalTintColor: UIColor?
    private var publisherTint: UIColor?

    func configureTheme(publisherTint: UIColor?) {
        self.publisherTint = publisherTint
        refreshTheme()
    }

    func refreshTheme() {
        tintColor = ThemeManager.shared.configuration == .standard ? (publisherTint ?? .altPrimary) : .themePrimary
        applyCardAppearance()
    }

    private func applyCardAppearance() {
        guard let blurView, let bannerView else { return } // Outlets may not yet exist during nib loading.
        let config = ThemeManager.shared.configuration
        if config == .standard {
            blurView.backgroundColor = originalTintColor ?? tintColor
            blurView.contentView.backgroundColor = UIColor(resource: .blurTint)
            bannerView.button.progressTintColor = originalTintColor ?? tintColor
        } else {
            let opacity: CGFloat = UIAccessibility.isReduceTransparencyEnabled ? 1 : CGFloat(config.materialOpacity)
            blurView.backgroundColor = nil
            blurView.contentView.backgroundColor = UIColor.themeCard.withAlphaComponent(opacity)
            bannerView.button.progressTintColor = .themePrimary
        }
    }
            
    override func awakeFromNib()
    {
        super.awakeFromNib()
        
        // Prevent temporary unsatisfiable constraint errors due to UIView-Encapsulated-Layout constraints.
        self.contentView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.contentView.preservesSuperviewLayoutMargins = true
        
        self.bannerView.backgroundEffectView.isHidden = true
        
        self.blurView.layer.cornerRadius = 20
        self.blurView.layer.masksToBounds = true
        
        self.update()
    }
    
    override func tintColorDidChange()
    {
        super.tintColorDidChange()
        
        if self.tintAdjustmentMode != .dimmed
        {
            self.originalTintColor = self.tintColor
        }
        
        self.update()
    }
    
    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes)
    {
        // Animates transition to new attributes.
        let animator = UIViewPropertyAnimator(springTimingParameters: UISpringTimingParameters()) {
            self.layoutIfNeeded()
        }
        animator.startAnimation()
    }
    
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView?
    {
        let view = super.hitTest(point, with: event)
        
        if view == self.versionDescriptionTextView
        {
            // Forward touches on the text view (but not on the nested "more" button)
            // so cell selection works as expected.
            return self
        }
        else
        {
            return view
        }
    }
    
//    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority, verticalFittingPriority: UILayoutPriority) -> CGSize
//    {
//        // Ensure cell is laid out so it will report correct size.
//        self.versionDescriptionTextView.setNeedsLayout()
//        self.versionDescriptionTextView.layoutIfNeeded()
//        
//        let size = super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontalFittingPriority, verticalFittingPriority: verticalFittingPriority)
//        
//        return size
//    }
}

private extension UpdateCollectionViewCell
{
    func update()
    {
        guard versionDescriptionTextView != nil, blurView != nil, bannerView != nil else { return }
        switch self.mode
        {
        case .collapsed: self.versionDescriptionTextView.isCollapsed = true
        case .expanded: self.versionDescriptionTextView.isCollapsed = false
        }
        
        applyCardAppearance()
        
        self.setNeedsLayout()
        self.layoutIfNeeded()
    }
}

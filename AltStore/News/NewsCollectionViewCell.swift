//
//  NewsCollectionViewCell.swift
//  AltStore
//
//  Created by Riley Testut on 8/29/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

final class NewsCollectionViewCell: UICollectionViewCell
{
    @IBOutlet var titleLabel: UILabel!
    @IBOutlet var captionLabel: UILabel!
    @IBOutlet var imageView: UIImageView!
    @IBOutlet var contentBackgroundView: UIView!
    
    private var articleTint: UIColor?

    func configureTheme(articleTint: UIColor) {
        self.articleTint = articleTint
        refreshTheme()
    }

    func refreshTheme() {
        guard let articleTint else { return }
        let configuration = ThemeManager.shared.configuration
        if configuration.isClassicAppearance {
            // Preserve the original publisher-filled story card in Classic.
            contentBackgroundView.backgroundColor = articleTint
            titleLabel.textColor = .white
            captionLabel.textColor = .white
            captionLabel.alpha = 0.75
        } else {
            contentBackgroundView.backgroundColor = .themeCard
            titleLabel.textColor = .themeText
            captionLabel.textColor = .themeSecondaryText
            captionLabel.alpha = 1
        }

        // The source-colored stroke is decorative, not part of the artwork,
        // palette, or status indicators. Always clear both layer properties
        // when disabled so reused cells cannot retain a previous source tint.
        let showBorder = !configuration.isClassicAppearance && configuration.showsNewsColorBorders
        contentBackgroundView.layer.borderWidth = showBorder ? 1 : 0
        contentBackgroundView.layer.borderColor = showBorder ? articleTint.cgColor : nil
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        articleTint = nil
        contentBackgroundView.layer.borderWidth = 0
        contentBackgroundView.layer.borderColor = nil
    }

    func updateTitleFont() {
        let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .title2).bolded()
        titleLabel.font = UIFont(descriptor: descriptor, size: 0.0)
    }

    override func awakeFromNib()
    {
        super.awakeFromNib()
        self.updateTitleFont()
        
        self.contentView.preservesSuperviewLayoutMargins = true
        
        self.contentBackgroundView.layer.cornerRadius = 30
        self.contentBackgroundView.clipsToBounds = true
        
        self.imageView.layer.cornerRadius = 30
        self.imageView.clipsToBounds = true
    }
}

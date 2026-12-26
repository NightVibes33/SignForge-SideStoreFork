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
        if ThemeManager.shared.configuration == .standard {
            // Preserve the original publisher-colored story card in Classic.
            contentBackgroundView.backgroundColor = articleTint
            contentBackgroundView.layer.borderWidth = 0
            contentBackgroundView.layer.borderColor = nil
            titleLabel.textColor = .white
            captionLabel.textColor = .white
            captionLabel.alpha = 0.75
        } else {
            contentBackgroundView.backgroundColor = .themeCard
            // Keep the publisher's color visible without painting it behind arbitrary user-selected text.
            contentBackgroundView.layer.borderWidth = 1
            contentBackgroundView.layer.borderColor = articleTint.cgColor
            titleLabel.textColor = .themeText
            captionLabel.textColor = .themeSecondaryText
            captionLabel.alpha = 1
        }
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

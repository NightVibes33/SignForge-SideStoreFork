//
//  AddSourceTextFieldCell.swift
//  AltStore
//
//  Created by Riley Testut on 10/17/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

class AddSourceTextFieldCell: UICollectionViewCell
{
    let textField: UITextField
    
    private let backgroundEffectView: UIVisualEffectView
    private let imageView: UIImageView
    private var materialSignature: SideStoreChrome.MaterialSignature?
    
    override init(frame: CGRect)
    {
        self.textField = UITextField(frame: frame)
        self.textField.translatesAutoresizingMaskIntoConstraints = false
        self.textField.placeholder = "apps.sidestore.io"
        self.textField.textContentType = .URL
//        self.textField.keyboardType = .URL    // we can add multiple sources now delimited by spaces/newline so we use normal keyboard not url keyboard
        self.textField.returnKeyType = .done
        self.textField.autocapitalizationType = .none
        self.textField.autocorrectionType = .no
        self.textField.spellCheckingType = .no
        self.textField.enablesReturnKeyAutomatically = true
        self.textField.tintColor = .themePrimary
        self.textField.textColor = .themeText
        self.textField.attributedPlaceholder = NSAttributedString(
            string: "apps.sidestore.io", attributes: [.foregroundColor: UIColor.themeSecondaryText])
        
        #if !os(tvOS)
        let blurEffect = UIBlurEffect(style: .systemChromeMaterial)
        #else
        let blurEffect = UIBlurEffect(style: .regular)
        #endif
        self.backgroundEffectView = UIVisualEffectView(effect: blurEffect)
        self.backgroundEffectView.translatesAutoresizingMaskIntoConstraints = false
        self.backgroundEffectView.clipsToBounds = true
        self.backgroundEffectView.backgroundColor = .themeCard
        
        let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .bold)
        let image = UIImage(systemName: "link", withConfiguration: config)?.withRenderingMode(.alwaysTemplate)
        self.imageView = UIImageView(image: image)
        self.imageView.translatesAutoresizingMaskIntoConstraints = false
        self.imageView.contentMode = .center
        self.imageView.tintColor = .themeSecondary
        
        super.init(frame: frame)

        NotificationCenter.default.addObserver(self, selector: #selector(materialChanged(_:)),
                                               name: ThemeManager.themeDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(materialChanged(_:)),
                                               name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        self.applyMaterial()
        
        self.contentView.preservesSuperviewLayoutMargins = true
        
        self.backgroundEffectView.contentView.addSubview(self.imageView)
        self.backgroundEffectView.contentView.addSubview(self.textField)
        self.contentView.addSubview(self.backgroundEffectView)
        
        NSLayoutConstraint.activate([
            self.backgroundEffectView.leadingAnchor.constraint(equalTo: self.contentView.layoutMarginsGuide.leadingAnchor),
            self.backgroundEffectView.trailingAnchor.constraint(equalTo: self.contentView.layoutMarginsGuide.trailingAnchor),
            self.backgroundEffectView.topAnchor.constraint(equalTo: self.contentView.topAnchor),
            self.backgroundEffectView.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor),
            
            self.imageView.widthAnchor.constraint(equalToConstant: 44),
            self.imageView.heightAnchor.constraint(equalToConstant: 44),
            self.imageView.centerYAnchor.constraint(equalTo: self.backgroundEffectView.centerYAnchor),
            
            self.textField.topAnchor.constraint(equalTo: self.backgroundEffectView.topAnchor, constant: 15),
            self.textField.bottomAnchor.constraint(equalTo: self.backgroundEffectView.bottomAnchor, constant: -15),
            self.textField.trailingAnchor.constraint(equalTo: self.backgroundEffectView.trailingAnchor, constant: -15),
            
            self.imageView.leadingAnchor.constraint(equalTo: self.backgroundEffectView.leadingAnchor, constant: 15),
            self.textField.leadingAnchor.constraint(equalToSystemSpacingAfter: self.imageView.trailingAnchor, multiplier: 1.0),
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if self.window != nil { self.applyMaterial() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle ||
           previousTraitCollection?.accessibilityContrast != traitCollection.accessibilityContrast {
            self.applyMaterial()
        }
    }

    @objc private func materialChanged(_ notification: Notification) {
        if self.window != nil { self.applyMaterial() }
    }

    private func applyMaterial() {
        #if os(iOS)
        let blur: UIBlurEffect.Style = .systemChromeMaterial
        #else
        let blur: UIBlurEffect.Style = .regular
        #endif
        // Native glass behind a real custom input, never a private override of
        // the system keyboard, navigation bar, or text input behavior.
        SideStoreChrome.applyMaterial(to: self.backgroundEffectView, signature: &self.materialSignature,
                                     systemBlur: blur, systemBackplate: .themeCard, nativeControl: true)
    }
    
    override func layoutSubviews()
    {
        super.layoutSubviews()
        
        self.backgroundEffectView.layer.cornerRadius = self.backgroundEffectView.bounds.midY
    }
}

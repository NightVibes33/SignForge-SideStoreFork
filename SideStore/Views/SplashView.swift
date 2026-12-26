//
//  SplashView.swift
//  SideStore
//
//  Created by Magesh K on 14/8/26.
//  Copyright © 2026 SideStore. All rights reserved.
//

import SwiftUI
import UIKit

@MainActor
final class SplashViewModel: ObservableObject {
    @Published var status: String = ""

    func updateStatus(_ text: String) {
        status = text
    }
}

// The system-owned LaunchScreen.storyboard is static. Only our SwiftUI
// loading cover can reflect an alternate icon chosen at runtime.
@MainActor
private enum SplashIconLoader {
    private static let catalog: SplashIconCatalog = {
        let data = Bundle.main.url(forResource: "AltIcons", withExtension: "plist")
            .flatMap { try? Data(contentsOf: $0) }
        return SplashIconCatalog(data: data)
    }()

    static var selectedPreviewName: String {
        catalog.previewName(for: UIApplication.shared.alternateIconName)
    }

    static func image(for previewName: String) -> UIImage {
        let image = UIImage(named: previewName)
            ?? UIImage(named: catalog.originalPreviewName)
            ?? UIImage(named: "AppIcon")
            ?? UIImage(named: "AppIcon60x60")
            ?? UIImage(systemName: "app.fill")
            ?? UIImage()

        // This logo displays at 104pt (312px at 3x). Prepare a single
        // bounded thumbnail rather than decoding every alternate preview.
        let size = CGSize(width: 320, height: 320)
        guard image.size.width > size.width || image.size.height > size.height else { return image }
        return image.preparingThumbnail(of: size) ?? image
    }
}

@MainActor
struct SplashView: View {
    @ObservedObject var viewModel: SplashViewModel
    @State private var isBreathing = false
    @State private var logoName: String
    @State private var logoImage: UIImage

    init(viewModel: SplashViewModel) {
        self.viewModel = viewModel
        let previewName = SplashIconLoader.selectedPreviewName
        _logoName = State(initialValue: previewName)
        _logoImage = State(initialValue: SplashIconLoader.image(for: previewName))
    }

    private func refreshLogo() {
        let previewName = SplashIconLoader.selectedPreviewName
        guard previewName != logoName else { return }
        logoName = previewName
        logoImage = SplashIconLoader.image(for: previewName)
    }

    var body: some View {
        ZStack {
            #if !os(tvOS)
                Color(uiColor: .themeBackground)
                    .ignoresSafeArea()
            #else
                Color.black
                    .ignoresSafeArea()
            #endif

            VStack(spacing: 16) {
                Spacer()

                Image(uiImage: logoImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 104, height: 104)
                    .cornerRadius(24)
                    .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
                    .scaleEffect(isBreathing ? 1.05 : 1.0)
                    .animation(
                        .easeInOut(duration: 1.8).repeatForever(autoreverses: true),
                        value: isBreathing
                    )
                    .onAppear {
                        isBreathing = true
                    }

                Text(Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String ?? "SideStore")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundColor(Color(uiColor: .themeText))

                Spacer()

                if !viewModel.status.isEmpty {
                    Text(viewModel.status)
                        .font(.system(size: 14))
                        .foregroundColor(Color(uiColor: .themeSecondaryText))
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 48)
        }
        .onAppear { refreshLogo() }
        // The picker posts only after the system confirms the change. Always
        // reread the system value, not its optimistic selection or payload.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didChangeAppIconNotification)) { _ in
            refreshLogo()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshLogo()
        }
    }
}

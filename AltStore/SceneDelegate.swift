//
//  SceneDelegate.swift
//  AltStore
//
//  Created by Riley Testut on 7/6/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit


final class SceneDelegate: UIResponder, UIWindowSceneDelegate
{
    var window: UIWindow?
    private var themeUpdateScheduled = false
    private var paletteRevision = 0
    private var lastConfiguration: ThemeConfiguration?
    private var lastReducedTransparency: Bool?
    private let styledWindows = NSHashTable<UIWindow>.weakObjects()

    @objc private func scheduleThemeUpdate() {
        guard !themeUpdateScheduled else { return }
        themeUpdateScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self else { return }
            self.themeUpdateScheduled = false
            self.applyCurrentTheme()
        }
    }

    private func applyCurrentTheme() {
        guard let window else { return }
        let configuration = ThemeManager.shared.configuration
        let reduced = UIAccessibility.isReduceTransparencyEnabled
        // The News border switch is local to News, not a global appearance
        // change. Skip scene-wide bar rebuilds and dynamic UIColor invalidation.
        var chromeConfiguration = configuration
        chromeConfiguration.showsNewsColorBorders = true
        let changed = lastConfiguration != chromeConfiguration || lastReducedTransparency != reduced
        lastConfiguration = chromeConfiguration
        lastReducedTransparency = reduced
        if changed { paletteRevision &+= 1 }
        let style: UIUserInterfaceStyle
        switch configuration.appearance {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark, .amoled: style = .dark
        }
        for candidate in window.windowScene?.windows ?? [window] {
            // Own scene window plus app-owned peer windows; never theme system keyboards/pickers.
            let owned = candidate === window || candidate.rootViewController.map {
                Bundle(for: type(of: $0)) == Bundle.main
            } == true
            guard owned, changed || !styledWindows.contains(candidate) else { continue }
            styledWindows.add(candidate)
            if candidate.overrideUserInterfaceStyle != style { candidate.overrideUserInterfaceStyle = style }
            if #available(iOS 17.0, tvOS 17.0, *) {
                candidate.traitOverrides[SideStorePaletteRevisionTrait.self] = paletteRevision
            }
            candidate.tintColor = .themePrimary
            candidate.backgroundColor = .themeBackground
            SideStoreChrome.updateVisibleChrome(candidate.rootViewController)
        }
    }


    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions)
    {
        debugLog("[SceneDelegate] scene(willConnectTo:) invoked")
        // Use this method to optionally configure and attach the UIWindow `window` to the provided UIWindowScene `scene`.
        // If using a storyboard, the `window` property will automatically be initialized and attached to the scene.
        // This delegate does not imply the connecting scene or session are new (see `application:configurationForConnectingSceneSession` instead).
        guard let _ = (scene as? UIWindowScene) else { return }
        
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleThemeUpdate), name: ThemeManager.themeDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleThemeUpdate), name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(scheduleThemeUpdate), name: UIWindow.didBecomeVisibleNotification, object: nil)
        applyCurrentTheme()
        handleIncomingContexts(connectionOptions.urlContexts)
    }

    func sceneWillEnterForeground(_ scene: UIScene)
    {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to undo the changes made on entering the background.
        
        // applicationWillEnterForeground is _not_ called when launching app,
        // whereas sceneWillEnterForeground _is_ called when launching.
        // As a result, DatabaseManager might not be started yet, so just return if it isn't
        // (since all these methods are called separately during app startup).
        guard DatabaseManager.shared.isStarted else { return }
        
        Task {
            await AppManager.shared.reconcileInstalledApps()
            await WidgetDataManager.publishCurrentInstalledAppsIfNeeded(in: DatabaseManager.shared.viewContext)
        }
    }

    func sceneDidBecomeActive(_ scene: UIScene)
    {
        debugLog("[SceneDelegate] sceneDidBecomeActive() invoked")
        applyCurrentTheme()
        defer {
            // dump sidebackup logs if any
            Task.detached { await AppDelegate.dumpSideBackupLogsIfNeeded() }
        }
        
        if DatabaseManager.shared.isStarted {
            Task {
                await WidgetDataManager.publishCurrentInstalledAppsIfNeeded(in: DatabaseManager.shared.viewContext)
            }
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene)
    {
        // Called as the scene transitions from the foreground to the background.
        // Use this method to save data, release shared resources, and store enough scene-specific state information
        // to restore the scene back to its current state.
        
        guard UIApplication.shared.applicationState == .background else { return }
        
        // Make sure to update AppDelegate.applicationDidEnterBackground() as well.

        guard let oneMonthAgo = Calendar.current.date(byAdding: .month, value: -1, to: Date()) else { return }
        
        let midnightOneMonthAgo = Calendar.current.startOfDay(for: oneMonthAgo)
        Task.detached(priority: .background) {
            do
            {
                try await DatabaseManager.shared.purgeLoggedErrors(before: midnightOneMonthAgo)
            }
            catch
            {
                debugLog("[SideStore] Failed to purge logged errors before \(midnightOneMonthAgo). \(error)")
            }
        }
        
    }
    
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>)
    {
        handleIncomingContexts(URLContexts)
    }

    private func handleIncomingContexts(_ contexts: Set<UIOpenURLContext>) {
        if !contexts.isEmpty, contexts.allSatisfy({ $0.url.isFileURL && $0.url.pathExtension.lowercased() == "ipa" }) {
            // UIKit supplies an unordered set; give a multi-file handoff a stable order.
            for item in contexts.sorted(by: { $0.url.absoluteString < $1.url.absoluteString }) {
                URLHandler.shared.handle(item.url)
            }
        } else if let item = contexts.first {
            URLHandler.shared.handle(item.url)
        }
    }
}



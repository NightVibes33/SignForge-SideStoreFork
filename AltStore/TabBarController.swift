//
//  TabBarController.swift
//  AltStore
//
//  Created by Riley Testut on 9/19/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit

// MARK: - Favorites navigation layout (Foundation only)
enum FavoritesTabPreference
{
    static let key = "SideStore.showsFavoritesTab"
    static let didChangeNotification = Notification.Name("SideStoreFavoritesTabPreferenceDidChange")
    
    enum Tab: Int, CaseIterable
    {
        case news
        case sources
        case browse
        case myApps
        case settings
        case favorites
        
        var identifier: String
        {
            switch self
            {
            case .news: return "news"
            case .sources: return "sources"
            case .browse: return "browse"
            case .myApps: return "myApps"
            case .settings: return "settings"
            case .favorites: return "favorites"
            }
        }
    }
    
    static let originalTabs: [Tab] = [.news, .sources, .browse, .myApps, .settings]
    
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key) // Absent key is OFF for upgrades and fresh installs.
    }
    
    static func orderedTabs(enabled: Bool, supportsSidebar: Bool) -> [Tab] {
        guard enabled else { return originalTabs }
        if supportsSidebar { return originalTabs + [.favorites] }
        // UIKit replaces the fifth visible slot with More when six tabs are present.
        // Keep Settings directly visible so toggling from User Customizations never
        // relocates its active navigation controller into More mid-interaction.
        return [.browse, .myApps, .favorites, .settings, .sources, .news]
    }

    static func restoredSelection(previous: Tab?, enabled: Bool, supportsSidebar: Bool,
                                  hidden: Set<Tab> = []) -> Tab {
        let visible = orderedTabs(enabled: enabled, supportsSidebar: supportsSidebar)
            .filter { !hidden.contains($0) || $0 == .settings || $0 == .favorites }
        if let previous, visible.contains(previous) { return previous }
        // Another window can be on Favorites when it is disabled; move to Browse
        // (or Settings if Browse was explicitly hidden in the iPad sidebar).
        return visible.contains(.browse) ? .browse : .settings
    }
}
// MARK: - End favorites navigation layout

extension TabBarController
{
    private typealias Tab = FavoritesTabPreference.Tab
}

final class TabBarController: UITabBarController
{
    private var initialSegue: (identifier: String, sender: Any?)?
    
    private var _viewDidAppear = false
    
    private var sourcesViewController: SourcesViewController!
    private var badgeObservations = [NSKeyValueObservation]()
    private var sidebarTabsByIdentifier = [String: AnyObject]()
    private var rootNavigationControllers = [UINavigationController]()
    private var lastSidebarShowing: Bool?
    private var sidebarOpenedAtLaunch = false
    private var sentinels = [ObjectIdentifier: SafeAreaSentinelView]()
    private var launchCoverActive = false
    private var persistsSidebarState = false
    private var originalTitleModes = [ObjectIdentifier: UINavigationItem.LargeTitleDisplayMode]()
    private var originalPrefersLargeTitles = [ObjectIdentifier: Bool]()
    private var needsTopSnap = Set<ObjectIdentifier>()
    private var needsTabBarRefresh = false
    private var lastTabSelection = Date.distantPast
    private var reassertScheduledAfterSelection = false
    
    // Tab group mode: UIKit only shows content for root tabs, so the group's own view controller is a host that embeds the
    // selected child's navigation controller. Needs proper testing on device.
    private let groupHost = GroupHostViewController()
    private var groupActive = false
    private var groupTimer: Timer?
    private var groupHealthChecks = 0
    private var tabFactory: (() -> [AnyObject])?
    private var navigationControllersByIdentifier = [String: UINavigationController]()
    #if os(iOS)
    private var favoritesUpdateScheduled = false
    private var originalCustomizableControllers: [UIViewController]?
    #endif
    
    /// Experimental: the system only lets users drag-reorder sidebar rows that live inside a `UITabGroup`
    /// with `allowsReordering`. The cost is that the tab bar layout then shows one "SideStore" tab (with a menu)
    /// plus Settings, instead of five tabs. Set to false to go back to five flat tabs.
    private static var usesSidebarTabGroup: Bool { UserDefaults.standard.usesSidebarTabGroup }
    private static let usesUITabs = true
    
    /// Bisecting the floating tab bar's selector glitch: set to false to stop touching the title modes entirely.
    private static let centersTitlesInSidebar = true
    private static let tabGroupCrashedKey = "SideStore.tabGroupCrashed.v4"
    private static let tabGroupAttemptKey = "SideStore.tabGroupAttemptInProgress.v4"
    private static let tabGroupNoticeKey = "SideStore.tabGroupNoticePending"
    private static let sidebarVisibleKey = "SideStore.sidebarVisible"
    nonisolated(unsafe) private static var chainedExceptionHandler: (@convention(c) (NSException) -> Void)?
    private static let hiddenTabsKey = "SideStore.hiddenTabs"
    private static let tabOrderKey = "SideStore.tabOrder"
    
    private static var savedSidebarVisible: Bool
    {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: sidebarVisibleKey) == nil ? true : defaults.bool(forKey: sidebarVisibleKey)
    }
    
    required init?(coder aDecoder: NSCoder)
    {
        super.init(coder: aDecoder)
        
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.presentSources(_:)), name: AppDelegate.addSourceDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(TabBarController.openErrorLog(_:)), name: ToastView.openErrorLogNotification, object: nil)
        #if os(iOS)
        NotificationCenter.default.addObserver(self, selector: #selector(favoritesPreferenceChanged(_:)),
                                               name: FavoritesTabPreference.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(favoritesPreferenceChanged(_:)),
                                               name: UIScene.didActivateNotification, object: nil)
        #endif
    }
    
    override func viewDidLoad() 
    {
        super.viewDidLoad()
        debugLog("[TabBarController] viewDidLoad()")
        
        // Capture the original storyboard relationships before applying any optional layout.
        // All deep-link routing below uses controller identity, never mutable tab position.
        if let controllers = self.viewControllers {
            for tab in FavoritesTabPreference.originalTabs where controllers.indices.contains(tab.rawValue) {
                if let navigation = controllers[tab.rawValue] as? UINavigationController {
                    self.navigationControllersByIdentifier[tab.identifier] = navigation
                }
            }
        }
        self.navigationControllersByIdentifier[Tab.browse.identifier]?.tabBarItem.image = UIImage(systemName: "bag")
        self.sourcesViewController = self.navigationControllersByIdentifier[Tab.sources.identifier]?.viewControllers.first as? SourcesViewController
        
        #if os(iOS)
        self.originalCustomizableControllers = self.customizableViewControllers
        self.applyFavoritesPreference(atLaunch: true)
        #endif
        self.configureSidebarIfNeeded()
    }
    
    override func viewWillAppear(_ animated: Bool)
    {
        super.viewWillAppear(animated)
        self.showSidebarOnLaunchIfPossible()
        SideStoreChrome.apply(to: tabBar)
        #if os(iOS)
        self.scheduleFavoritesTabUpdate()
        #endif
    }
    
    override func viewDidLayoutSubviews()
    {
        super.viewDidLayoutSubviews()
        self.installSentinelIfNeeded()
        self.reassertTitleMode()
    }
    
    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        debugLog("[TabBarController] viewDidAppear() — TabBarController is now visible")
        
        _viewDidAppear = true
        #if os(iOS)
        self.scheduleFavoritesTabUpdate()
        #endif
        
        self.showSidebarOnLaunchIfPossible()
        self.installSentinelIfNeeded()
        self.selectFirstVisibleTabIfNeeded()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.endLaunchCover()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.preloadTabs()
        }
        
        if UserDefaults.standard.bool(forKey: Self.tabGroupNoticeKey), self.presentedViewController == nil
        {
            UserDefaults.standard.set(false, forKey: Self.tabGroupNoticeKey)
            
            let alert = UIAlertController(title: "Sidebar tab group disabled",
                                          message: "The grouped sidebar didn't work on the last launch (a crash or empty content), so it was switched off and flat tabs are used. Drag-to-reorder in the sidebar is unavailable.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            self.present(alert, animated: true)
        }
        
        if let (identifier, sender) = self.initialSegue
        {
            self.initialSegue = nil
            self.performSegue(withIdentifier: identifier, sender: sender)
        }
    }
    
    override func performSegue(withIdentifier identifier: String, sender: Any?)
    {
        guard _viewDidAppear else {
            self.initialSegue = (identifier, sender)
            return
        }
        
        super.performSegue(withIdentifier: identifier, sender: sender)
    }
}

extension TabBarController
{
    @objc func presentSources(_ sender: Any)
    {
        if let presentedViewController = self.presentedViewController
        {
            presentedViewController.dismiss(animated: true) {
                self.presentSources(sender)
            }
            
            return
        }
                
        if let notification = (sender as? Notification), let sourceURL = notification.userInfo?[AppDelegate.addSourceDeepLinkURLKey] as? URL
        {
            self.sourcesViewController?.deepLinkSourceURL = sourceURL
        }
        
        self.select(.sources)
    }
}

private extension TabBarController
{
    @objc func importApp(_ notification: Notification)
    {
        self.select(.myApps)
    }

    @objc func openErrorLog(_ notification: Notification)
    {
        self.select(.settings)
    }
    
    #if os(iOS)
    @objc func favoritesPreferenceChanged(_ notification: Notification) {
        guard self.isViewLoaded else { return }
        if notification.name == UIScene.didActivateNotification,
           let scene = notification.object as? UIScene,
           scene !== self.viewIfLoaded?.window?.windowScene { return }
        self.scheduleFavoritesTabUpdate()
    }

    func scheduleFavoritesTabUpdate() {
        let enabled = FavoritesTabPreference.isEnabled()
        let installed = self.navigationControllersByIdentifier[Tab.favorites.identifier] != nil
        guard enabled != installed, !self.favoritesUpdateScheduled else { return }
        self.favoritesUpdateScheduled = true
        // Let the SwiftUI toggle finish its binding update before UIKit changes
        // the tab layout. Coalesce rapid on/off changes into the last persisted value.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.favoritesUpdateScheduled = false
            guard let window = self.viewIfLoaded?.window,
                  window.windowScene?.activationState == .foregroundActive else { return }
            if let transition = self.activeNavigationController?.transitionCoordinator ?? self.transitionCoordinator,
               transition.isAnimated,
               transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.scheduleFavoritesTabUpdate() }) {
                return
            }
            self.applyFavoritesPreference(atLaunch: false)
        }
    }

    private func currentTabIdentity() -> Tab? {
        if #available(iOS 18.0, *), self.sidebarTabsActive {
            let child = (self.selectedTab as? UITabGroup)?.selectedChild ?? self.selectedTab
            if let id = child?.identifier, let tab = Tab.allCases.first(where: { $0.identifier == id }) {
                return tab
            }
            if self.groupActive, let current = self.groupHost.current,
               let tab = Tab.allCases.first(where: { self.navigationControllersByIdentifier[$0.identifier] === current }) {
                return tab
            }
        }
        guard let selected = self.selectedViewController else { return nil }
        if let tab = Tab.allCases.first(where: { self.navigationControllersByIdentifier[$0.identifier] === selected }) {
            return tab
        }
        // The More list itself is not a tab route. If UIKit is displaying a
        // specific overflow stack, identify it by its owned controller objects.
        if selected === self.moreNavigationController {
            let overflowStack = self.moreNavigationController.viewControllers
            return Tab.allCases.first(where: { tab in
                guard let navigation = self.navigationControllersByIdentifier[tab.identifier] else { return false }
                return overflowStack.contains { controller in
                    controller === navigation || navigation.viewControllers.contains(where: { $0 === controller })
                }
            })
        }
        return nil
    }

    func makeFavoritesNavigationController() -> UINavigationController {
        let favorites = FavoritesViewController()
        let navigation = ForwardingNavigationController(rootViewController: favorites)
        navigation.tabBarItem = UITabBarItem(title: NSLocalizedString("Favorites", comment: ""),
                                             image: UIImage(systemName: "heart"),
                                             selectedImage: UIImage(systemName: "heart.fill"))
        navigation.tabBarItem.accessibilityIdentifier = "favorites.tab"
        return navigation
    }

    func discardFavoritesNavigationController() {
        guard let removed = self.navigationControllersByIdentifier.removeValue(forKey: Tab.favorites.identifier) else { return }
        let navKey = ObjectIdentifier(removed)
        self.sentinels.removeValue(forKey: navKey)?.removeFromSuperview()
        self.originalPrefersLargeTitles.removeValue(forKey: navKey)
        if let root = removed.viewControllers.first {
            let key = ObjectIdentifier(root)
            self.originalTitleModes.removeValue(forKey: key)
            self.needsTopSnap.remove(key)
        }
    }

    func applyFavoritesPreference(atLaunch: Bool) {
        let enabled = FavoritesTabPreference.isEnabled()
        let installed = self.navigationControllersByIdentifier[Tab.favorites.identifier] != nil
        guard enabled != installed,
              FavoritesTabPreference.originalTabs.allSatisfy({ self.navigationControllersByIdentifier[$0.identifier] != nil }) else { return }

        let previous = atLaunch ? nil : self.currentTabIdentity()
        if enabled { self.navigationControllersByIdentifier[Tab.favorites.identifier] = self.makeFavoritesNavigationController() }

        let applied: Bool
        if #available(iOS 18.0, *), !atLaunch, self.sidebarTabsActive,
           FavoritesTabPreference.originalTabs.allSatisfy({ self.sidebarTabsByIdentifier[$0.identifier] is UITab }) {
            applied = self.updateSidebarFavorites(enabled: enabled, previous: previous)
        } else {
            // Modern iPad converts its initial storyboard controllers below.
            let supportsSidebar: Bool
            if #available(iOS 18.0, *), atLaunch {
                supportsSidebar = Self.usesUITabs && UIDevice.current.userInterfaceIdiom == .pad
            } else {
                supportsSidebar = false
            }
            applied = self.updateClassicFavorites(enabled: enabled, previous: previous, supportsSidebar: supportsSidebar)
        }

        if !applied {
            // Keep the controller/layout map consistent if the storyboard or
            // sidebar structure was unexpected. Do not destroy existing routes.
            if enabled { self.discardFavoritesNavigationController() }
            return
        }
        if !enabled { self.discardFavoritesNavigationController() }
        SideStoreChrome.updateVisibleChrome(self)
    }

    private func updateClassicFavorites(enabled: Bool, previous: Tab?, supportsSidebar: Bool) -> Bool {
        let order = FavoritesTabPreference.orderedTabs(enabled: enabled, supportsSidebar: supportsSidebar)
        let controllers = order.compactMap { self.navigationControllersByIdentifier[$0.identifier] }
        guard controllers.count == order.count else { return false }
        let target = FavoritesTabPreference.restoredSelection(previous: previous, enabled: enabled,
                                                               supportsSidebar: supportsSidebar)
        guard let selected = self.navigationControllersByIdentifier[target.identifier] else { return false }

        // The original navigation controller instances and their stacks are
        // reused; do not reconstruct any storyboard tabs or pop Settings. UIKit
        // manages overflow tabs and supports selecting them by controller identity.
        UIView.performWithoutAnimation {
            self.setViewControllers(controllers, animated: false)
            if enabled && !supportsSidebar {
                // Disable native More reordering so Favorites & Settings stay direct.
                self.customizableViewControllers = []
                SideStoreChrome.apply(to: self.moreNavigationController.navigationBar)
            } else if !enabled {
                self.customizableViewControllers = self.originalCustomizableControllers
            }
            self.selectedViewController = selected
        }
        return true
    }
    #endif

    /// iPad on iOS 18+: rebuild the storyboard tabs as `UITab`s so the system offers the sidebar.
    /// The existing navigation controllers are reused as-is, so deep links and per-tab state keep working.
    /// iPhone and iPad on iOS 17 and earlier keep the regular tab bar.
    func configureSidebarIfNeeded()
    {
        #if os(iOS)
        guard Self.usesUITabs, #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad,
              let navigationControllers = self.viewControllers
        else { return }
        let activeTabs = FavoritesTabPreference.orderedTabs(
            enabled: self.navigationControllersByIdentifier[Tab.favorites.identifier] != nil,
            supportsSidebar: true
        )
        guard navigationControllers.count == activeTabs.count,
              activeTabs.allSatisfy({ self.navigationControllersByIdentifier[$0.identifier] != nil })
        else { return }
        // Rebuild from the current controller map if the grouped sidebar's
        // health check later falls back to flat tabs, even after a live toggle.
        self.tabFactory = { [weak self] in
            guard let self else { return [] }
            return self.makeSidebarTabs().map { $0 as AnyObject }
        }
        let tabs = Self.applySavedOrder(to: self.makeSidebarTabs())
        
        // Hidden tabs are saved in one list whichever layout hid them, so the group and the flat tab bar agree.
        let savedHidden = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenTabsKey) ?? [])
        for tab in tabs where tab.allowsHiding { tab.isHidden = savedHidden.contains(tab.identifier) }
        
        self.rootNavigationControllers = navigationControllers.compactMap { $0 as? UINavigationController }
        for tab in tabs { self.sidebarTabsByIdentifier[tab.identifier] = tab }
        
        self.mode = .tabSidebar
        self.customizationIdentifier = "SideStore.MainTabs"
        
        // An attempt flag that is still set means the previous launch died while building the grouped tabs.
        // This does not depend on any exception handler, so it also works when another one is installed.
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.tabGroupAttemptKey)
        {
            if let reason = defaults.string(forKey: "SideStore.tabGroupCrashReason") { debugLog("[TabGroup] previous crash: \(reason)") }
            defaults.set(true, forKey: Self.tabGroupCrashedKey)
            defaults.set(true, forKey: Self.tabGroupNoticeKey)
            defaults.set(false, forKey: Self.tabGroupAttemptKey)
        }
        
        if Self.usesSidebarTabGroup, !defaults.bool(forKey: Self.tabGroupCrashedKey)
        {
            defaults.set(true, forKey: Self.tabGroupAttemptKey)
            defaults.synchronize()
            
            // All enabled tabs, Settings included, remain children so sidebar ordering works.
            let group = UITabGroup(title: "SideStore",
                                   image: UIImage(systemName: "square.grid.2x2"),
                                   identifier: "group.main",
                                   children: tabs) { [weak self] _ in
                // UIKit requires every root tab, groups included, to have a view controller.
                return self?.groupHost ?? UIViewController()
            }
            group.allowsReordering = true
            self.sidebarTabsByIdentifier[group.identifier] = group
            
            // The failing assertion can't be caught from Swift, but its text can be saved on the way down and read on the next launch.
            let previousHandler = NSGetUncaughtExceptionHandler()
            Self.chainedExceptionHandler = previousHandler
            NSSetUncaughtExceptionHandler { exception in
                UserDefaults.standard.set("\(exception.name.rawValue): \(exception.reason ?? "nil")", forKey: "SideStore.tabGroupCrashReason")
                UserDefaults.standard.synchronize()
                TabBarController.chainedExceptionHandler?(exception)
            }
            self.tabs = [group]
            NSSetUncaughtExceptionHandler(previousHandler)
            
            group.selectedChild = self.firstVisibleTab() ?? tabs.first
            self.groupActive = true
            self.syncGroupContent()
            self.startGroupSupervision()
            
            defaults.set(false, forKey: Self.tabGroupAttemptKey)
        }
        else
        {
            self.tabs = tabs
        }
        
        self.observeBadges(for: tabs)
        self.delegate = self
        
        // Open on the first tab that isn't hidden, not always News.
        if !self.groupActive { self.selectedTab = self.firstVisibleTab() ?? tabs.first }
        self.showSidebarOnLaunchIfPossible()
        #endif
    }
    
    #if os(iOS)
    @available(iOS 18.0, *)
    private func makeSidebarTab(_ tab: Tab) -> UITab? {
        guard let viewController = self.navigationControllersByIdentifier[tab.identifier] else { return nil }
        // Asset icons and SF Symbols have different intrinsic sizes; normalize
        // to one canvas so the sidebar label layout stays unchanged.
        let iconSize = CGSize(width: 24, height: 24)
        let item = UITab(title: viewController.tabBarItem.title ?? viewController.title ?? "",
                         image: Self.normalizedIcon(viewController.tabBarItem.image, size: iconSize),
                         identifier: tab.identifier) { _ in viewController }
        item.allowsHiding = tab != .settings && tab != .favorites
        return item
    }

    @available(iOS 18.0, *)
    func makeSidebarTabs() -> [UITab] {
        FavoritesTabPreference.orderedTabs(
            enabled: self.navigationControllersByIdentifier[Tab.favorites.identifier] != nil,
            supportsSidebar: true
        ).compactMap { self.makeSidebarTab($0) }
    }

    @available(iOS 18.0, *)
    private func updateSidebarFavorites(enabled: Bool, previous: Tab?) -> Bool {
        let group = self.groupActive ? self.sidebarTabsByIdentifier["group.main"] as? UITabGroup : nil
        if self.groupActive && group == nil { return false }
        let current = group?.children ?? self.tabs
        let originalIDs = Set(FavoritesTabPreference.originalTabs.map(\.identifier))
        guard originalIDs.isSubset(of: Set(current.map(\.identifier))) else { return false }

        // Preserve the actual visible order and every existing UITab/controller
        // instance. Only the optional Favorites item is inserted or removed.
        let rank = Self.savedTabRanks(group?.displayOrderIdentifiers ?? current.map(\.identifier))
        var next = current.enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.identifier] ?? (rank.count + lhs.offset)
            let r = rank[rhs.element.identifier] ?? (rank.count + rhs.offset)
            return l < r
        }.map { $0.element }.filter { $0.identifier != Tab.favorites.identifier }
        if enabled {
            guard let favorites = self.makeSidebarTab(.favorites) else { return false }
            next.append(favorites)
        }
        let hidden = Set(Tab.allCases.filter { tab in
            next.contains { $0.identifier == tab.identifier && $0.allowsHiding && $0.isHidden }
        })
        let target = FavoritesTabPreference.restoredSelection(previous: previous, enabled: enabled,
                                                               supportsSidebar: true, hidden: hidden)
        guard let selected = next.first(where: { $0.identifier == target.identifier }) else { return false }

        if let group, !enabled,
           group.selectedChild?.identifier == Tab.favorites.identifier ||
           self.groupHost.current === self.navigationControllersByIdentifier[Tab.favorites.identifier] {
            // Detach the removed child's navigation view before removing its
            // tab object from the grouped host.
            group.selectedChild = selected
            self.selectedTab = group
            self.syncGroupContent()
        }
        self.sidebarTabsByIdentifier.removeValue(forKey: Tab.favorites.identifier)
        for item in next { self.sidebarTabsByIdentifier[item.identifier] = item }
        self.rootNavigationControllers = next.compactMap { self.navigationControllersByIdentifier[$0.identifier] }

        UIView.performWithoutAnimation {
            if let group {
                // Public UIKit supports changing UITabGroup.children dynamically.
                // Do not replace the existing group/host or its navigation stacks.
                group.children = next
                group.displayOrderIdentifiers = next.map(\.identifier)
                for item in next where !item.allowsHiding { item.isHidden = false }
                group.selectedChild = selected
                self.selectedTab = group
                self.syncGroupContent()
            } else {
                self.setTabs(next, animated: false)
                for item in next where !item.allowsHiding { item.isHidden = false }
                self.selectedTab = selected
            }
        }
        self.observeBadges(for: next)
        return true
    }
    #endif

    // MARK: - Saved tab preferences (Foundation only)
    nonisolated static func savedTabRanks(_ saved: [String]) -> [String: Int] {
        // Old, migrated, or manually restored preferences can repeat an identifier.
        Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }
    // MARK: - End saved tab preferences

    /// Puts tabs in the order saved from the sidebar group, so the flat tab bar and the group share one order.
    /// Tabs missing from the saved list keep their default position after the listed ones. Needs proper testing.
    @available(iOS 18.0, *)
    static func applySavedOrder(to tabs: [UITab]) -> [UITab]
    {
        guard UserDefaults.standard.sharesTabOrder,
              let saved = UserDefaults.standard.stringArray(forKey: Self.tabOrderKey), !saved.isEmpty
        else { return tabs }
        
        let rank = savedTabRanks(saved)
        return tabs.enumerated().sorted { lhs, rhs in
            let l = rank[lhs.element.identifier] ?? (saved.count + lhs.offset)
            let r = rank[rhs.element.identifier] ?? (saved.count + rhs.offset)
            return l < r
        }.map { $0.element }
    }
    
    /// First enabled tab that is not hidden. Settings can't be hidden, so there is always one.
    @available(iOS 18.0, *)
    func firstVisibleTab() -> UITab?
    {
        #if os(iOS)
        guard #available(iOS 18.0, *) else { return nil }
        
        let saved = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenTabsKey) ?? [])
        for tab in Tab.allCases
        {
            guard let uiTab = self.sidebarTabsByIdentifier[tab.identifier] as? UITab else { continue }
            if !uiTab.isHidden, (!uiTab.allowsHiding || !saved.contains(tab.identifier)) { return uiTab }
        }
        #endif
        return nil
    }
    
    /// When the selected tab gets hidden (or was hidden in an earlier session), move to the first one that is still shown.
    func selectFirstVisibleTabIfNeeded()
    {
        #if os(iOS)
        guard #available(iOS 18.0, *), self.sidebarTabsActive else { return }
        let group = self.selectedTab as? UITabGroup
        guard let selected = group?.selectedChild ?? self.selectedTab, selected.isHidden || selected.parent?.isHidden == true else { return }
        guard let first = self.firstVisibleTab(), first !== selected else { return }
        
        if let group, self.groupActive
        {
            group.selectedChild = first
            self.syncGroupContent()
        }
        else
        {
            self.selectedTab = first
        }
        #endif
    }
    
    // MARK: Tab group support
    
    /// The navigation controller currently on screen, whether it is a regular tab or embedded in the group's host.
    var activeNavigationController: UINavigationController?
    {
        if self.groupActive { return self.groupHost.current as? UINavigationController }
        return self.selectedViewController as? UINavigationController
    }
    
    /// Shows the selected group child's navigation controller inside the host. UIKit does not do this for group children.
    @available(iOS 18.0, *)
    func syncGroupContent()
    {
        guard self.groupActive else { return }
        let group = self.selectedTab as? UITabGroup
        guard let identifier = (group?.selectedChild ?? self.selectedTab)?.identifier,
              let navigationController = self.navigationControllersByIdentifier[identifier],
              self.groupHost.current !== navigationController else { return }
        
        self.groupHost.show(navigationController)
        self.installSentinelIfNeeded()
        self.reassertTitleMode()
    }
    
    /// UIKit gives no callback for every way a child can be selected in the sidebar, so the host is checked on a short timer.
    /// If nothing is ever displayed (the group's content never shows up), the group is switched off and the flat tabs come back.
    @available(iOS 18.0, *)
    func startGroupSupervision()
    {
        self.groupHealthChecks = 0
        self.groupTimer?.invalidate()
        self.groupTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.groupActive else { return }
                self.syncGroupContent()
                
                self.groupHealthChecks += 1
                guard self.groupHealthChecks == 12 || self.groupHealthChecks == 20 else { return }
                
                let visible = self.groupHost.current?.viewIfLoaded?.window != nil
                if !visible { self.disableGroup(reason: "group content not on screen after \(self.groupHealthChecks) checks") }
            }
        }
    }
    
    @available(iOS 18.0, *)
    func disableGroup(reason: String)
    {
        guard self.groupActive else { return }
        debugLog("[TabGroup] falling back to flat tabs: \(reason)")
        
        self.groupActive = false
        self.groupTimer?.invalidate()
        self.groupTimer = nil
        
        let group = self.selectedTab as? UITabGroup
        let selectedIdentifier = (group?.selectedChild ?? self.selectedTab)?.identifier
        self.groupHost.show(nil)
        
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: Self.tabGroupCrashedKey)
        defaults.set(true, forKey: Self.tabGroupNoticeKey)
        
        guard let rebuilt = self.tabFactory?() as? [UITab] else { return }
        let flat = Self.applySavedOrder(to: rebuilt)
        let hidden = Set(defaults.stringArray(forKey: Self.hiddenTabsKey) ?? [])
        for tab in flat
        {
            self.sidebarTabsByIdentifier[tab.identifier] = tab
            tab.isHidden = tab.allowsHiding && hidden.contains(tab.identifier)
        }
        
        self.tabs = flat
        self.observeBadges(for: flat)
        if let selectedIdentifier, let match = flat.first(where: { $0.identifier == selectedIdentifier }) { self.selectedTab = match }
    }
    
    @available(iOS 18.0, *)
    func observeBadges(for tabs: [UITab])
    {
        // The My Apps update badge is set on the navigation controller's tabBarItem, which UITab does not read.
        // Mirror every item's badge onto its UITab so the sidebar and the floating tab bar show it too.
        self.badgeObservations = tabs.compactMap { uiTab -> NSKeyValueObservation? in
            guard let tabBarItem = self.navigationControllersByIdentifier[uiTab.identifier]?.tabBarItem else { return nil }
            return tabBarItem.observe(\.badgeValue, options: [.initial, .new]) { [weak uiTab] item, _ in
                DispatchQueue.main.async { uiTab?.badgeValue = item.badgeValue }
            }
        }
    }
    
    /// Tabs brought back from the sidebar's Edit mode did not return to the floating tab bar, so rebuild its items once.
    /// Needs testing on device.
    func refreshTabBarItemsIfNeeded()
    {
        #if os(iOS)
        guard #available(iOS 18.0, *), self.needsTabBarRefresh else { return }
        self.needsTabBarRefresh = false
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.sidebar.isHidden else { self?.needsTabBarRefresh = true; return }
            UIView.performWithoutAnimation {
                self.setTabBarHidden(true, animated: false)
                self.setTabBarHidden(false, animated: false)
                // Re-applying the same tabs makes UIKit rebuild the tab bar's item list from each tab's current isHidden. Needs proper testing.
                if self.tabs.allSatisfy({ !($0 is UITabGroup) }) { self.setTabs(self.tabs, animated: false) }
            }
        }
        #endif
    }
    
    func showSidebarOnLaunchIfPossible()
    {
        #if os(iOS)
        guard !self.sidebarOpenedAtLaunch, #available(iOS 18.0, *), self.sidebarTabsActive else { return }
        
        let wantsSidebar = Self.savedSidebarVisible
        
        if !self.launchCoverActive, !self.persistsSidebarState, wantsSidebar
        {
            self.launchCoverActive = true
            self.view.alpha = 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.endLaunchCover() }
        }
        
        UIView.performWithoutAnimation {
            self.sidebar.isHidden = !wantsSidebar
            self.view.layoutIfNeeded()
        }
        
        if self.sidebar.isHidden == !wantsSidebar
        {
            self.sidebarOpenedAtLaunch = true
            
            // Set the sidebar's inline titles now, under the cover, so nothing slides to the top once the app is visible.
            if wantsSidebar, self.lastSidebarShowing != true
            {
                self.lastSidebarShowing = true
                self.applyTitleModes(sidebarShowing: true, animated: false)
            }
        }
        #endif
    }
    
    func endLaunchCover()
    {
        ViewPositionSnapshot.isSuspended = false
        if self.launchCoverActive
        {
            self.launchCoverActive = false
            UIView.animate(withDuration: 0.15) { self.view.alpha = 1 }
        }
        else if self.view.alpha < 1
        {
            self.view.alpha = 1
        }
        
        self.persistsSidebarState = true
    }
    
    func installSentinelIfNeeded()
    {
        guard Date().timeIntervalSince(self.lastTabSelection) > 0.7 else { return }
        guard Self.centersTitlesInSidebar, UIDevice.current.userInterfaceIdiom == .pad, !self.rootNavigationControllers.isEmpty else { return }
        guard let navigationController = self.activeNavigationController, navigationController.isViewLoaded else { return }
        
        let key = ObjectIdentifier(navigationController)
        if let existing = self.sentinels[key], existing.superview === navigationController.view { return }
        
        let sentinel = SafeAreaSentinelView(frame: CGRect(x: 0, y: 0, width: 1, height: navigationController.view.bounds.height))
        sentinel.autoresizingMask = [.flexibleHeight]
        sentinel.isUserInteractionEnabled = false
        sentinel.isHidden = false
        sentinel.alpha = 0.001
        sentinel.onChange = { [weak self, weak navigationController] inset in
            guard let self, let navigationController, navigationController === self.activeNavigationController else { return }
            self.sidebarInsetChanged(inset)
        }
        
        navigationController.view.addSubview(sentinel)
        self.sentinels[key] = sentinel
        
        DispatchQueue.main.async { [weak sentinel, weak self] in
            guard let sentinel else { return }
            sentinel.layoutIfNeeded()
            sentinel.onChange?(sentinel.safeAreaInsets.left)
            self?.reassertTitleMode()
        }
    }
    
    func sidebarInsetChanged(_ inset: CGFloat)
    {
        let sidebarShowing = inset > 50
        guard sidebarShowing != self.lastSidebarShowing else { return }
        
        // Launching in the tab bar needs no title changes; the storyboard's own modes are already right.
        if self.lastSidebarShowing == nil, !sidebarShowing
        {
            self.lastSidebarShowing = false
            return
        }
        
        self.lastSidebarShowing = sidebarShowing
        
        if self.persistsSidebarState
        {
            UserDefaults.standard.set(sidebarShowing, forKey: Self.sidebarVisibleKey)
        }
        
        if !sidebarShowing { self.refreshTabBarItemsIfNeeded() }
        
        // Flip the titles together with the layout change (not after it), so the old header never lingers or goes missing.
        let animated = self.persistsSidebarState
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastSidebarShowing == sidebarShowing else { return }
            self.applyTitleModes(sidebarShowing: sidebarShowing, animated: animated)
        }
    }
    
    static func scrollView(of viewController: UIViewController) -> UIScrollView?
    {
        guard viewController.isViewLoaded else { return nil }
        if let scrollView = viewController.view as? UIScrollView { return scrollView }
        return viewController.view.subviews.compactMap { $0 as? UIScrollView }.first
    }
    
    func snapToTopIfNeeded(_ navigationController: UINavigationController, final: Bool = true)
    {
        guard let root = navigationController.viewControllers.first, self.needsTopSnap.contains(ObjectIdentifier(root)),
              let scrollView = Self.scrollView(of: root) else { return }
        
        if final { self.needsTopSnap.remove(ObjectIdentifier(root)) }
        guard !scrollView.isTracking, !scrollView.isDragging, !scrollView.isDecelerating else { return }
        
        scrollView.layoutIfNeeded()
        let top = -scrollView.adjustedContentInset.top
        if abs(scrollView.contentOffset.y - top) > 0.5
        {
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: top), animated: false)
        }
        
        debugLog("[TitleMode] snap \(final ? "final" : "pass"): offset \(scrollView.contentOffset.y), top inset \(scrollView.adjustedContentInset.top)")
    }
    
    func reassertTitleMode()
    {
        let sinceSelection = Date().timeIntervalSince(self.lastTabSelection)
        if sinceSelection < 0.7
        {
            if !self.reassertScheduledAfterSelection
            {
                self.reassertScheduledAfterSelection = true
                DispatchQueue.main.asyncAfter(deadline: .now() + (0.7 - sinceSelection) + 0.05) { [weak self] in
                    self?.reassertScheduledAfterSelection = false
                    self?.installSentinelIfNeeded()
                    self?.reassertTitleMode()
                }
            }
            return
        }
        
        if let visible = self.activeNavigationController, !self.needsTopSnap.isEmpty
        {
            for delay in [0.05, 0.3]
            {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.snapToTopIfNeeded(visible, final: delay > 0.1) }
            }
        }
        
        guard Self.centersTitlesInSidebar, let showing = self.lastSidebarShowing, !self.launchCoverActive,
              let navigationController = self.activeNavigationController,
              let root = navigationController.viewControllers.first else { return }
        
        let key = ObjectIdentifier(root)
        let current = root.navigationItem.largeTitleDisplayMode
        let ownsMyAppsHeading = root is MyAppsViewController
        
        if ownsMyAppsHeading
        {
            // My Apps renders its own collection heading and inline title. Never
            // restore its storyboard large title when the grouped sidebar closes.
            // Keep the existing navigation-bar preference for pushed children.
            let desiredPrefers = showing ? false : (self.originalPrefersLargeTitles[ObjectIdentifier(navigationController)] ?? true)
            guard current != .never || navigationController.navigationBar.prefersLargeTitles != desiredPrefers else { return }
        }
        else if showing
        {
            guard current != .never || navigationController.navigationBar.prefersLargeTitles else { return }
            if self.originalTitleModes[key] == nil { self.originalTitleModes[key] = current }
        }
        else
        {
            guard let original = self.originalTitleModes[key],
                  current != original || navigationController.navigationBar.prefersLargeTitles != (self.originalPrefersLargeTitles[ObjectIdentifier(navigationController)] ?? true) else { return }
        }
        
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastSidebarShowing == showing else { return }
            self.applyTitleModes(sidebarShowing: showing, animated: false)
        }
    }
    
    func preloadTabs()
    {
        let controllers = self.rootNavigationControllers
        for (index, controller) in controllers.enumerated()
        {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.15) {
                controller.loadViewIfNeeded()
                controller.viewControllers.first?.loadViewIfNeeded()
            }
        }
        
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(controllers.count) * 0.15 + 0.1) { [weak self] in
            self?.reassertTitleMode()
        }
    }
    
    func applyTitleModes(sidebarShowing: Bool, animated: Bool = true)
    {
        for navigationController in self.rootNavigationControllers
        {
            guard let root = navigationController.viewControllers.first else { continue }
            let key = ObjectIdentifier(root)
            let ownsMyAppsHeading = root is MyAppsViewController
            
            if ownsMyAppsHeading {
                // Its collection heading owns its scroll position, not the native
                // large-title correction used by the other tabs.
                self.needsTopSnap.remove(key)
            } else if let scrollView = Self.scrollView(of: root), scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 2 {
                self.needsTopSnap.insert(key)
            }
            
            let navKey = ObjectIdentifier(navigationController)
            if self.originalPrefersLargeTitles[navKey] == nil
            {
                self.originalPrefersLargeTitles[navKey] = navigationController.navigationBar.prefersLargeTitles
            }
            let desiredPrefers = sidebarShowing ? false : (self.originalPrefersLargeTitles[navKey] ?? true)
            if navigationController.navigationBar.prefersLargeTitles != desiredPrefers
            {
                navigationController.navigationBar.prefersLargeTitles = desiredPrefers
            }
            
            if !ownsMyAppsHeading, self.originalTitleModes[key] == nil
            {
                self.originalTitleModes[key] = root.navigationItem.largeTitleDisplayMode
            }
            
            let desired: UINavigationItem.LargeTitleDisplayMode = (sidebarShowing || ownsMyAppsHeading) ? .never : (self.originalTitleModes[key] ?? .automatic)
            if root.navigationItem.largeTitleDisplayMode != desired
            {
                root.navigationItem.largeTitleDisplayMode = desired
            }
        }
        
        if let visible = self.activeNavigationController
        {
            visible.navigationBar.sizeToFit()
            
            UIView.animate(withDuration: animated ? 0.25 : 0) {
                visible.navigationBar.setNeedsLayout()
                visible.navigationBar.layoutIfNeeded()
                visible.view.layoutIfNeeded()
                self.snapToTopIfNeeded(visible, final: false)
            }
            
            for delay in [0.05, 0.3]
            {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.snapToTopIfNeeded(visible, final: delay > 0.1)
                }
            }
            
            debugLog("[TitleMode] sidebar=\(sidebarShowing) prefersLarge=\(visible.navigationBar.prefersLargeTitles) barHeight=\(visible.navigationBar.frame.height) mode=\(String(describing: visible.viewControllers.first?.navigationItem.largeTitleDisplayMode.rawValue))")
        }
    }
    
    static func normalizedIcon(_ image: UIImage?, size: CGSize) -> UIImage?
    {
        guard let image, image.size.width > 0, image.size.height > 0 else { return image }
        
        let scale = min(size.width / image.size.width, size.height / image.size.height)
        let drawSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(x: (size.width - drawSize.width) / 2, y: (size.height - drawSize.height) / 2)
        
        let format = UIGraphicsImageRendererFormat.preferred()
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let rendered = renderer.image { _ in
            image.withTintColor(.black, renderingMode: .alwaysOriginal).draw(in: CGRect(origin: origin, size: drawSize))
        }
        
        return rendered.withRenderingMode(.alwaysTemplate)
    }
    
    /// Identity-based selection for both UITab groups and classic UIKit tabs, including More.
    private func select(_ tab: Tab)
    {
        #if os(iOS)
        if #available(iOS 18.0, *), self.sidebarTabsActive,
           let match = self.sidebarTabsByIdentifier[tab.identifier] as? UITab
        {
            if self.groupActive, let group = self.sidebarTabsByIdentifier["group.main"] as? UITabGroup
            {
                group.selectedChild = match
                self.selectedTab = group
                self.syncGroupContent()
            }
            else
            {
                self.selectedTab = match
            }
            return
        }
        #endif
        
        if let controller = self.navigationControllersByIdentifier[tab.identifier],
           self.viewControllers?.contains(where: { $0 === controller }) == true {
            self.selectedViewController = controller
        }
    }
    
    var sidebarTabsActive: Bool
    {
        #if os(iOS)
        if #available(iOS 18.0, *)
        {
            return Self.usesUITabs && UIDevice.current.userInterfaceIdiom == .pad && !self.tabs.isEmpty
        }
        #endif
        return false
    }
}

private final class SafeAreaSentinelView: UIView
{
    var onChange: ((CGFloat) -> Void)?
    
    override func safeAreaInsetsDidChange()
    {
        super.safeAreaInsetsDidChange()
        self.onChange?(self.safeAreaInsets.left)
    }
}

@available(iOS 18.0, *)
extension TabBarController: UITabBarControllerDelegate
{
    func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool
    {
        self.lastTabSelection = Date()
        return true
    }
    
    func tabBarController(_ tabBarController: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?)
    {
        self.lastTabSelection = Date()
        if let root = (self.activeNavigationController)?.viewControllers.first, root.isViewLoaded
        {
            debugLog("[TabSwitch] \(selectedTab.identifier): sidebar \(self.sidebar.isHidden ? "hidden" : "shown"), margins [\(root.view.layoutMargins.left), \(root.view.layoutMargins.right)], safe left \(root.view.safeAreaInsets.left), width \(root.view.bounds.width)")
        }
        self.syncGroupContent()
    }
    
    func tabBarController(_ tabBarController: UITabBarController, displayOrderDidChangeFor group: UITabGroup)
    {
        // Saved in the order the sidebar now shows, then used by the flat tab bar on the next launch.
        let order = group.displayOrderIdentifiers
        debugLog("[TabOrder] changed: \(order)")
        guard UserDefaults.standard.sharesTabOrder else { return }
        UserDefaults.standard.set(order, forKey: Self.tabOrderKey)
    }
    
    func tabBarController(_ tabBarController: UITabBarController, visibilityDidChangeFor tabs: [UITab])
    {
        debugLog("[TabVisibility] changed: \(tabs.map { "\($0.identifier)=\($0.isHidden ? "hidden" : "shown")" })")
        let hidden = Tab.allCases.compactMap { tab -> String? in
            guard let uiTab = self.sidebarTabsByIdentifier[tab.identifier] as? UITab, uiTab.isHidden else { return nil }
            return tab.identifier
        }
        UserDefaults.standard.set(hidden, forKey: Self.hiddenTabsKey)
        
        if tabs.contains(where: { !$0.isHidden })
        {
            self.needsTabBarRefresh = true
            if self.sidebar.isHidden { self.refreshTabBarItemsIfNeeded() }
        }
        
        self.selectFirstVisibleTabIfNeeded()
    }
}

/// Content of the tab group. UIKit only swaps view controllers for root tabs, so this embeds the selected child's navigation controller.
private final class GroupHostViewController: UIViewController
{
    private(set) var current: UIViewController?
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        self.view.backgroundColor = .clear
    }
    
    func show(_ viewController: UIViewController?)
    {
        guard self.current !== viewController else { return }
        
        if let old = self.current
        {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        
        self.current = viewController
        guard let viewController else { return }
        
        self.addChild(viewController)
        viewController.view.frame = self.view.bounds
        viewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(viewController.view)
        viewController.didMove(toParent: self)
    }
}

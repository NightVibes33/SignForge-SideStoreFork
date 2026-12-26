//
//  FeaturedViewController.swift
//  AltStore
//
//  Created by Riley Testut on 11/8/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import CoreData
import Combine
@preconcurrency import Nuke

extension UIAction.Identifier
{
    fileprivate static let showAllApps = Self("io.sidestore.ShowAllApps")
    fileprivate static let showSourceDetails = Self("io.sidestore.ShowSourceDetails")
}

extension FeaturedViewController
{
    // Open-ended because each Source is its own section
    private struct Section: RawRepresentable, Equatable
    {
        static let recentlyUpdated = Section(rawValue: 0)
        static let categories = Section(rawValue: 1)
        static let featuredHeader = Section(rawValue: 2)
        
        let rawValue: Int
        
        var isFeaturedAppsSection: Bool {
            return self.rawValue > Section.featuredHeader.rawValue
        }
        
        init(rawValue: Int)
        {
            self.rawValue = rawValue
        }
    }
    
    private enum ReuseID: String
    {
        case recent = "RecentCell"
        case category = "CategoryCell"
        case featuredApp = "FeaturedAppCell"
    }
    
    private enum ElementKind: String
    {
        case sectionHeader
        case sourceHeader
        case button
    }
}

class FeaturedViewController: UICollectionViewController
{
    // Browse's storyboard root. Append bounded pages of IDs; materialize only visible source/app cells.
    private static let pageSize = 6
    private struct PageIDs: @unchecked Sendable {
        // NSManagedObjectID is thread-safe; no NSManagedObject ever crosses contexts.
        let recent: [NSManagedObjectID]
        let categories: [String]
        let shelves: [(NSManagedObjectID, [NSManagedObjectID])]
        let hasNext: Bool
    }
    private var recent: [NSManagedObjectID] = []
    private var categories: [StoreCategory] = []
    private var shelves: [(source: NSManagedObjectID, apps: [NSManagedObjectID])] = []
    private var pageCursor = CatalogScrollCursor<NSManagedObjectID>()
    private var loading: Bool { pageCursor.isLoading }
    private var insertingSections = false
    private var pendingReset = false
    private var loadError: Error?
    private var task: Task<Void, Never>?
    private var updates: AnyCancellable?
    private var needsRefresh = true
    private var appeared = false
    private let artworkOwner = UUID()
    private lazy var reader = DatabaseManager.shared.persistentContainer.newBackgroundContext()
    private lazy var retrySourceItem = UIBarButtonItem(title: NSLocalizedString("Retry", comment: ""), style: .plain, target: self, action: #selector(retrySources))
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let navigationSpinner = UIActivityIndicatorView(style: .medium)
    private lazy var loadingItem = UIBarButtonItem(customView: navigationSpinner)
    private var pendingPositionSnapshot: ViewPositionSnapshot?
    private var lastSnapshotLeftInset: CGFloat = 0
    private var appliedHorizontalMargins: [CGFloat] = []
    
    private var globalSearchText: String?
    private var searchController: UISearchController!
    private var searchBrowseViewController: BrowseViewController!
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        
        self.title = NSLocalizedString("Browse", comment: "")
        
        let layout = Self.makeLayout()
        self.collectionView.collectionViewLayout = layout
        
        self.collectionView.dataSource = self
        self.collectionView.prefetchDataSource = nil
        self.collectionView.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: "EmptyShelf")
        spinner.hidesWhenStopped = true
        self.collectionView.backgroundView = spinner
        self.updateScrollStatus()
        updates = AppManager.shared.$updateSourcesResult.dropFirst().receive(on: RunLoop.main).sink { [weak self] result in
            guard let self, case .some(.success) = result else { return }
            self.needsRefresh = true
            if self.appeared && self.shelves.isEmpty && !self.loading { self.loadPage(reset: true) }
        }
        
        self.collectionView.register(AppBannerCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.recent.rawValue)
        self.collectionView.register(LargeIconCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.category.rawValue)
        self.collectionView.register(AppCardCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.featuredApp.rawValue)
        
        self.collectionView.register(UICollectionViewListCell.self, forSupplementaryViewOfKind: ElementKind.sectionHeader.rawValue, withReuseIdentifier: ElementKind.sectionHeader.rawValue)
        self.collectionView.register(IconButtonCollectionReusableView.self, forSupplementaryViewOfKind: ElementKind.sourceHeader.rawValue, withReuseIdentifier: ElementKind.sourceHeader.rawValue)
        self.collectionView.register(ButtonCollectionReusableView.self, forSupplementaryViewOfKind: ElementKind.button.rawValue, withReuseIdentifier: ElementKind.button.rawValue)
        
        self.collectionView.backgroundColor = .themeBackground
        spinner.color = .themeSecondary
        self.collectionView.directionalLayoutMargins.leading = 20
        self.collectionView.directionalLayoutMargins.trailing = 20
        
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        self.searchBrowseViewController = storyboard.instantiateViewController(identifier: "browseViewController") { coder in
            let browseViewController = BrowseViewController(coder: coder)
            return browseViewController
        }
        
        self.searchController = UISearchController(searchResultsController: self.searchBrowseViewController)
        self.searchController.searchResultsUpdater = self
        self.searchController.obscuresBackgroundDuringPresentation = false
        
        #if !os(tvOS)
        self.navigationItem.searchController = self.searchController
        self.navigationItem.hidesSearchBarWhenScrolling = true
        
        self.navigationItem.largeTitleDisplayMode = .always
        #endif
    }
    
    /// Cells and every kind of supplementary view (section titles, source headers, "See All"), not just the standard header/footer kinds.
    private var allLayoutRoots: [UIView]
    {
        // Includes the orthogonal scrolling container that holds the Categories cells, which isn't a reusable view itself.
        return self.collectionView.subviews.filter { !($0 is UIImageView) }
    }
    
    override func viewSafeAreaInsetsDidChange()
    {
        super.viewSafeAreaInsetsDidChange()
        
        debugLog("[SidebarAnimation] Browse: safe area changed, left inset \(self.view.safeAreaInsets.left)")
        guard self.viewIfLoaded?.window != nil, !self.appliedHorizontalMargins.isEmpty else { return }
        let left = self.view.safeAreaInsets.left
        guard abs(left - self.lastSnapshotLeftInset) > 0.5 else { return }
        self.lastSnapshotLeftInset = left
        self.pendingPositionSnapshot = ViewPositionSnapshot(roots: self.allLayoutRoots)
    }
    
    override func viewDidLayoutSubviews()
    {
        super.viewDidLayoutSubviews()
        self.applyPhoneTitleMargin()
        
        // Same flow as News and My Apps: react to the margins changing, apply the layout instantly, then slide
        // every view from where it was. Needs proper testing.
        let margins = [self.view.layoutMargins.left, self.view.layoutMargins.right]
        
        // The snapshot is taken when the safe area changes, which is the first layout pass of the sidebar resize.
        // Waiting for the margins instead ran the glide one pass late, after UIKit had already moved the cards.
        let marginsChanged = margins != self.appliedHorizontalMargins
        guard marginsChanged || self.pendingPositionSnapshot != nil else { return }
        
        let isInitialPass = self.appliedHorizontalMargins.isEmpty
        self.appliedHorizontalMargins = margins
        guard !isInitialPass else { self.pendingPositionSnapshot = nil; return }
        
        let snapshot = self.pendingPositionSnapshot ?? ViewPositionSnapshot(roots: self.allLayoutRoots)
        self.pendingPositionSnapshot = nil
        
        UIView.performWithoutAnimation {
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
        }
        snapshot.animateToCurrent(label: "Browse")
    }
    
    override func viewLayoutMarginsDidChange()
    {
        super.viewLayoutMarginsDidChange()
        self.view.setNeedsLayout()
    }
    
    override func viewDidAppear(_ animated: Bool) 
    {
        super.viewDidAppear(animated)
        
        self.navigationController?.navigationBar.tintColor = .themePrimary
        appeared = true
        BrowseArtworkWarmer.shared.activate(artworkOwner)
        updateArtworkLookahead()
        if needsRefresh { loadPage(reset: true) }
        else if !loading && pageCursor.nextPage == 0 { loadPage(reset: false) }
        else { if !insertingSections { collectionView.reloadData() }; maybeLoadMore() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        BrowseArtworkWarmer.shared.deactivate(artworkOwner)
        task?.cancel()
        task = nil
        pageCursor.cancelRequest()
        updateScrollStatus()
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // UIScrollViewDelegate's scroll callback is optional. The UIKit
        // superclass does not necessarily implement it; do not forward to super.
        maybeLoadMore()
        updateArtworkLookahead()
    }

    deinit { task?.cancel() }
}

private extension FeaturedViewController
{
    class func makeLayout() -> UICollectionViewCompositionalLayout
    {
        let config = UICollectionViewCompositionalLayoutConfiguration()
        config.interSectionSpacing = 0 // Must be 0 for Section.featuredHeader
        config.contentInsetsReference = .layoutMargins
        
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { (sectionIndex, layoutEnvironment) -> NSCollectionLayoutSection? in
            let section = Section(rawValue: sectionIndex)
            
            let spacing = 10.0
            let interSectionSpacing = 30.0
            let titleSize = NSCollectionLayoutSize(widthDimension: .estimated(100), heightDimension: .estimated(30))
            
            switch section
            {
            case .recentlyUpdated:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(AppBannerView.standardHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(AppBannerView.standardHeight * 2 + spacing))
                let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item, item]) // 2 items per group
                group.interItemSpacing = .fixed(spacing)
                
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = spacing
                layoutSection.orthogonalScrollingBehavior = .groupPagingCentered
                layoutSection.contentInsets.bottom = interSectionSpacing
                layoutSection.boundarySupplementaryItems = [
                    NSCollectionLayoutBoundarySupplementaryItem(layoutSize: titleSize, elementKind: ElementKind.sectionHeader.rawValue, alignment: .topLeading)
                ]
                return layoutSection
                
            case .categories:
                let itemWidth = (layoutEnvironment.container.effectiveContentSize.width - spacing) / 2
                let itemHeight = 90.0
                let itemSize = NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: .absolute(itemHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(itemHeight))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item, item]) // 2 items per group
                group.interItemSpacing = .fixed(spacing)
                
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = spacing
                layoutSection.orthogonalScrollingBehavior = .none
                layoutSection.contentInsets.bottom = interSectionSpacing
                layoutSection.boundarySupplementaryItems = [
                    NSCollectionLayoutBoundarySupplementaryItem(layoutSize: titleSize, elementKind: ElementKind.sectionHeader.rawValue, alignment: .topLeading)
                ]
                return layoutSection
                
            case .featuredHeader:
                // We don't want to show any items, so set height to 1.0
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .absolute(1.0))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.contentInsets.top = 0
                layoutSection.contentInsets.bottom = 0
                layoutSection.boundarySupplementaryItems = [
                    NSCollectionLayoutBoundarySupplementaryItem(layoutSize: titleSize, elementKind: ElementKind.sectionHeader.rawValue, alignment: .topLeading)
                ]
                return layoutSection
                
            case _ where section.isFeaturedAppsSection:
                let itemHeight: NSCollectionLayoutDimension = if #available(iOS 17, tvOS 17, *) { .uniformAcrossSiblings(estimate: 350) } else { .estimated(350) }
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: itemHeight)
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: itemHeight)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
                group.interItemSpacing = .fixed(spacing)
                
                let sourceHeaderSize = NSCollectionLayoutSize(widthDimension: .estimated(100), heightDimension: .absolute(30))
                let titleHeader = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: sourceHeaderSize, elementKind: ElementKind.sourceHeader.rawValue, alignment: .topLeading)
                
                let buttonSize = NSCollectionLayoutSize(widthDimension: .estimated(70), heightDimension: .absolute(30))
                let buttonHeader = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: buttonSize, elementKind: ElementKind.button.rawValue, alignment: .topTrailing)
                
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = spacing
                layoutSection.orthogonalScrollingBehavior = .groupPagingCentered
                layoutSection.contentInsets.top = 8
                layoutSection.contentInsets.bottom = interSectionSpacing
                layoutSection.boundarySupplementaryItems = [titleHeader, buttonHeader]
                return layoutSection
                
            default: return nil
            }
        }, configuration: config)
        
        return layout
    }
    
    func updateScrollStatus() {
        // Avoid navigation prompt height changes while scrolling. This small
        // indicator only occupies the existing bar, not the collection layout.
        navigationSpinner.accessibilityLabel = NSLocalizedString("Loading sources", comment: "")
        if loading { navigationSpinner.startAnimating() } else { navigationSpinner.stopAnimating() }
        navigationItem.rightBarButtonItems = loadError != nil ? [retrySourceItem] : loading ? [loadingItem] : []
        if loading && shelves.isEmpty { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    func updateArtworkLookahead() {
        guard appeared, isViewLoaded else { return }
        let paths = collectionView.indexPathsForVisibleItems
        let visible = Set(paths.compactMap { path -> NSManagedObjectID? in
            if path.section == 0, recent.indices.contains(path.item) {
                return recent[path.item]
            }
            let shelf = path.section - 3
            guard shelves.indices.contains(shelf), shelves[shelf].apps.indices.contains(path.item) else { return nil }
            return shelves[shelf].apps[path.item]
        })
        // Include remaining cards in the current horizontal shelf and next two
        // shelves; never walk all sources or collect all their app objects.
        var apps = [NSManagedObjectID]()
        if paths.isEmpty || paths.contains(where: { $0.section == 0 }) {
            apps.append(contentsOf: recent.filter { !visible.contains($0) })
        }
        var sources = [NSManagedObjectID]()
        if !shelves.isEmpty {
            let first = max(0, (paths.map(\.section).min() ?? 3) - 4)
            let last = min(shelves.count - 1, max(1, (paths.map(\.section).max() ?? 3) - 1))
            if first <= last {
                for index in first...last {
                    sources.append(shelves[index].source)
                    apps.append(contentsOf: shelves[index].apps.filter { !visible.contains($0) })
                    if apps.count >= 12 || sources.count >= 4 { break }
                }
            }
        }
        BrowseArtworkWarmer.shared.update(artworkOwner, apps: apps, sources: sources)
    }

    func maybeLoadMore() {
        guard appeared, !loading, !insertingSections,
              loadError == nil, pageCursor.hasMore, collectionView.bounds.height > 0 else { return }
        if !shelves.isEmpty {
            let tail = 3 + max(0, shelves.count - 2)
            guard collectionView.indexPathsForVisibleItems.contains(where: { $0.section >= tail }) else { return }
        }
        let remaining = collectionView.contentSize.height
            - (collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom)
        if remaining <= max(600, collectionView.bounds.height * 1.25) {
            loadPage(reset: false)
        }
    }

    @objc func retrySources() { loadPage(reset: false) }

    func loadPage(reset: Bool) {
        if insertingSections {
            if reset { pendingReset = true }
            return
        }
        if reset {
            BrowseArtworkWarmer.shared.clear(artworkOwner)
            task?.cancel()
            pageCursor = CatalogScrollCursor()
        }
        guard let token = pageCursor.begin() else { return }
        if reset {
            recent = []
            categories = []
            shelves = []
            collectionView.reloadData()
            collectionView.setContentOffset(
                CGPoint(x: collectionView.contentOffset.x, y: -collectionView.adjustedContentInset.top), animated: false)
        }
        let requested = pageCursor.nextPage
        if reset { needsRefresh = false }
        loadError = nil
        updateScrollStatus()
        let context = reader
        let pageSize = Self.pageSize
        let before = CFAbsoluteTimeGetCurrent()
        task = Task { [weak self] in
            do {
                let result: PageIDs = try await context.perform {
                    try Task.checkCancellation()
                    if requested == 0 {
                        context.reset()
                        try context.setQueryGenerationFrom(.current)
                    }
                    let visible = StoreApp.visibleAppsPredicate
                    func appIDs(_ filter: NSPredicate?, _ order: [NSSortDescriptor], _ limit: Int) throws -> [NSManagedObjectID] {
                        let q = NSFetchRequest<NSManagedObjectID>(entityName: "StoreApp")
                        q.resultType = .managedObjectIDResultType
                        q.includesPendingChanges = false
                        q.fetchLimit = limit
                        q.predicate = filter.map { NSCompoundPredicate(andPredicateWithSubpredicates: [visible, $0]) } ?? visible
                        q.sortDescriptors = order
                        return try context.fetch(q)
                    }
                    let tie = [NSSortDescriptor(key: "bundleIdentifier", ascending: true),
                               NSSortDescriptor(key: "sourceIdentifier", ascending: true)]
                    // Recent and category headers are fetched only once per session.
                    var recent = [NSManagedObjectID]()
                    var categoryNames = [String]()
                    if requested == 0 {
                        recent = try appIDs(nil, [NSSortDescriptor(keyPath: \StoreApp.latestSupportedVersion?.date, ascending: false),
                                                  NSSortDescriptor(key: "name", ascending: true)] + tie, 10)
                        for category in StoreCategory.allCases {
                            try Task.checkCancellation()
                            let filter = category == .other ? StoreApp.otherCategoryPredicate :
                                NSPredicate(format: "%K == %@", #keyPath(StoreApp._category), category.rawValue)
                            if try !appIDs(filter, [], 1).isEmpty { categoryNames.append(category.rawValue) }
                        }
                    }
                    let q = NSFetchRequest<NSManagedObjectID>(entityName: "Source")
                    q.resultType = .managedObjectIDResultType
                    q.includesPendingChanges = false
                    q.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true), NSSortDescriptor(key: "identifier", ascending: true)]
                    q.fetchOffset = requested * pageSize
                    q.fetchLimit = pageSize + 1
                    let sources = try context.fetch(q)
                    var groups = [(NSManagedObjectID, [NSManagedObjectID])]()
                    for id in sources.prefix(pageSize) {
                        try Task.checkCancellation()
                        let source = context.object(with: id)
                        let filter = NSPredicate(format: "%K == %@", #keyPath(StoreApp._source), source)
                        let order = [NSSortDescriptor(keyPath: \StoreApp.installedApp?.storeApp?.sourceIdentifier, ascending: true),
                                     NSSortDescriptor(keyPath: \StoreApp.featuringSource?.identifier, ascending: false),
                                     NSSortDescriptor(keyPath: \StoreApp.featuredSortID, ascending: true)] + tie
                        groups.append((id, try appIDs(filter, order, 5)))
                    }
                    return PageIDs(recent: recent, categories: categoryNames, shelves: groups, hasNext: sources.count > pageSize)
                }
                try Task.checkCancellation()
                guard let self, self.pageCursor.owns(token) else { return }
                let resolvedShelves = result.shelves.filter { self.source(with: $0.0) != nil }
                guard let newSources = self.pageCursor.accept(token, ids: resolvedShelves.map { $0.0 }, hasMore: result.hasNext) else { return }
                if !self.pageCursor.hasMore {
                    releaseCatalogReadSnapshot(context)
                }
                // Keep the original source order; no hydrated managed objects are held in the shelf index.
                var pending = Set(newSources)
                let additions = resolvedShelves.compactMap { entry -> (source: NSManagedObjectID, apps: [NSManagedObjectID])? in
                    guard pending.remove(entry.0) != nil else { return nil }
                    return (source: entry.0, apps: entry.1)
                }
                if requested == 0 {
                    self.recent = result.recent
                    self.categories = result.categories.compactMap(StoreCategory.init(rawValue:))
                    self.shelves = additions
                    self.collectionView.reloadData()
                } else if !additions.isEmpty {
                    let start = 3 + self.shelves.count
                    let sections = IndexSet(integersIn: start..<(start + additions.count))
                    self.insertingSections = true
                    UIView.performWithoutAnimation {
                        self.collectionView.performBatchUpdates({
                            self.shelves.append(contentsOf: additions)
                            self.collectionView.insertSections(sections)
                        }) { [weak self] _ in
                            guard let self else { return }
                            self.insertingSections = false
                            if self.pendingReset {
                                self.pendingReset = false
                                self.loadPage(reset: true)
                            } else {
                                self.maybeLoadMore()
                            }
                        }
                    }
                }
                self.updateScrollStatus()
                DispatchQueue.main.async { [weak self] in
                    self?.maybeLoadMore()
                    self?.updateArtworkLookahead()
                }
                debugLog("Featured Browse appended \(additions.count) sources, \(CFAbsoluteTimeGetCurrent() - before)s")
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.pageCursor.reject(token) else { return }
                self.loadError = error
                self.updateScrollStatus()
                ToastView(error: error).show(in: self)
            }
        }
    }

    func source(with id: NSManagedObjectID) -> Source? {
        guard let source = (try? DatabaseManager.shared.viewContext.existingObject(with: id)) as? Source,
              !source.isDeleted, source.managedObjectContext != nil else { return nil }
        return source
    }

    func app(at indexPath: IndexPath) -> StoreApp? {
        let id: NSManagedObjectID
        if indexPath.section == 0 {
            guard recent.indices.contains(indexPath.item) else { return nil }
            id = recent[indexPath.item]
        } else {
            let index = indexPath.section - 3
            guard shelves.indices.contains(index), shelves[index].apps.indices.contains(indexPath.item) else { return nil }
            id = shelves[index].apps[indexPath.item]
        }
        guard let app = (try? DatabaseManager.shared.viewContext.existingObject(with: id)) as? StoreApp,
              !app.isDeleted, app.managedObjectContext != nil else { return nil }
        return app
    }

}

private extension FeaturedViewController
{
    @IBSegueAction
    func makeBrowseViewController(_ coder: NSCoder, sender: Any) -> UIViewController?
    {
        if let category = sender as? StoreCategory
        {
            let browseViewController = BrowseViewController(category: category, coder: coder)
            return browseViewController
        }
        else if let source = sender as? Source
        {
            let browseViewController = BrowseViewController(source: source, coder: coder)
            return browseViewController
        }
        else
        {
            let browseViewController = BrowseViewController(coder: coder)
            return browseViewController
        }
    }
    
    @IBSegueAction
    func makeSourceDetailViewController(_ coder: NSCoder, sender: Any?) -> UIViewController?
    {
        guard let source = sender as? Source else { return nil }
        
        let sourceDetailViewController = SourceDetailViewController(source: source, coder: coder)
        return sourceDetailViewController
    }
    
    func showAllApps(for source: Source)
    {
        guard !source.isDeleted, source.managedObjectContext != nil else { return }
        self.performSegue(withIdentifier: "showBrowseViewController", sender: source)
    }
    
    func showSourceDetails(for source: Source)
    {
        guard !source.isDeleted, source.managedObjectContext != nil else { return }
        self.performSegue(withIdentifier: "showSourceDetails", sender: source)
    }
}

private extension FeaturedViewController
{
    @objc func performAppAction(_ sender: PillButton)
    {
        let point = self.collectionView.convert(sender.center, from: sender.superview)
        guard let indexPath = self.collectionView.indexPathForItem(at: point) else { return }
        
        guard let storeApp = self.app(at: indexPath) else { return }
        
        // if let installedApp = storeApp.installedApp, !installedApp.isUpdateAvailable
        if let installedApp = storeApp.installedApp, !installedApp.hasUpdate
        {
            self.open(installedApp)
        } else
        {
            let requestedID = storeApp.objectID
            self.install(storeApp, at: indexPath) { [weak self, weak sender] progress in
                guard let self, let sender, sender.isDescendant(of: self.collectionView) else { return }
                let point = self.collectionView.convert(sender.center, from: sender.superview)
                guard let path = self.collectionView.indexPathForItem(at: point),
                      self.app(at: path)?.objectID == requestedID else { return }
                sender.progress = progress
            }
        }
    }
    
    func install(_ storeApp: StoreApp, at indexPath: IndexPath, progressUpdateHandler: @escaping (Progress) -> Void)
    {
        InstallAppDialog.present(storeApp: storeApp, from: self) { [weak self] in
            guard let self, !storeApp.isDeleted, storeApp.managedObjectContext != nil else { return }
            let requestedID = storeApp.objectID
            let requestedBundleID = storeApp.bundleIdentifier
            let previousProgress = AppManager.shared.installationProgress(for: storeApp)
            guard previousProgress == nil else {
                previousProgress?.cancel()
                return
            }
            
            // if let installedApp = storeApp.installedApp, installedApp.isUpdateAvailable
            if let installedApp = storeApp.installedApp, installedApp.hasUpdate
            {
                let progress = AppManager.shared.update(installedApp, presentingViewController: self, completionHandler: finish(_:))
                progressUpdateHandler(progress)
            }
            else
            {
                let group = AppManager.shared.install(.app(storeApp), presentingViewController: self, completionHandler: finish(_:))
                progressUpdateHandler(group.progress)
            }
            
            func finish(_ result: Result<InstalledApp, Error>)
            {
                DispatchQueue.main.async {
                    switch result
                    {
                    case .failure(let error) where error is CancellationError: break // Ignore
                    case .failure(let error):
                        let toastView = ToastView(error: error)
                        toastView.opensErrorLog = true
                        toastView.show(in: self)
                        
                    case .success:
                        debugLog("Installed app \(requestedBundleID) from FeaturedViewController.")
                    }
                    
                    for indexPath in self.collectionView.indexPathsForVisibleItems
                    {
                        // Only need to reload if it's still visible.
                        
                        let item = self.app(at: indexPath)
                        guard item?.objectID == requestedID else { continue }
                        
                        UIView.performWithoutAnimation {
                            self.collectionView.reloadItems(at: [indexPath])
                        }
                    }
                }
            }
        }
    }
    
    func open(_ installedApp: InstalledApp)
    {
        UIApplication.shared.open(installedApp.openAppURL)
    }
}

extension FeaturedViewController
{
    override func numberOfSections(in collectionView: UICollectionView) -> Int {
        return 3 + shelves.count
    }

    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        switch section {
        case 0: return recent.count
        case 1: return categories.count
        case 2: return 0
        default: return shelves.indices.contains(section - 3) ? max(1, shelves[section - 3].apps.count) : 0
        }
    }

    override func collectionView(_ cv: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        if path.section == 1 {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: ReuseID.category.rawValue, for: path) as! LargeIconCollectionViewCell
            let category = categories[path.item]
            cell.textLabel.text = category.localizedName
            cell.imageView.image = UIImage(systemName: category.symbolName)
            var background = UIBackgroundConfiguration.clear()
            background.backgroundColor = .themeCard
            cell.imageView.tintColor = category.tintColor
            cell.textLabel.textColor = .themeText
            background.cornerRadius = 16
            cell.backgroundConfiguration = background
            return cell
        }
        guard let app = self.app(at: path) else {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "EmptyShelf", for: path) as! UICollectionViewListCell
            var content = UIListContentConfiguration.cell()
            content.textProperties.color = .themeSecondaryText
            cell.backgroundConfiguration = .clear()
            content.text = NSLocalizedString("No visible apps in this source", comment: "")
            cell.contentConfiguration = content
            return cell
        }
        let cell: UICollectionViewCell
        let banner: AppBannerView
        if path.section == 0 {
            let recentCell = cv.dequeueReusableCell(withReuseIdentifier: ReuseID.recent.rawValue, for: path) as! AppBannerCollectionViewCell
            recentCell.tintColor = .themePrimary
            recentCell.contentView.preservesSuperviewLayoutMargins = false
            recentCell.contentView.layoutMargins = .zero
            banner = recentCell.bannerView
            banner.button.isIndicatingActivity = false
            banner.configure(for: app, showsFavorite: true)
            if let date = app.latestSupportedVersion?.date {
                banner.subtitleLabel.text = Date().relativeDateString(since: date, dateFormatter: Date.mediumDateFormatter)
            }
            cell = recentCell
        } else {
            let card = cv.dequeueReusableCell(withReuseIdentifier: ReuseID.featuredApp.rawValue, for: path) as! AppCardCollectionViewCell
            // This shelf already has a source header; do not request a hidden badge.
            card.configure(for: app, showSourceIcon: false, showsFavorite: true)
            card.prefersPagingScreenshots = false
            banner = card.bannerView
            banner.sourceIconImageView.isHidden = true
            cell = card
        }
        banner.button.removeTarget(self, action: #selector(performAppAction(_:)), for: .primaryActionTriggered)
        banner.button.addTarget(self, action: #selector(performAppAction(_:)), for: .primaryActionTriggered)
        banner.iconImageView.image = nil
        banner.iconImageView.isIndicatingActivity = true
        let id = app.objectID
        let url = app.iconURL
        BrowseArtworkWarmer.shared.prioritizeVisible(url, owner: artworkOwner)
        if let cached = ImagePipeline.shared.cache[url] {
            banner.iconImageView.image = cached.image
            banner.iconImageView.isIndicatingActivity = false
            return cell
        }
        Task { @MainActor [weak self, weak cell, weak banner] in
            let image = try? await ImagePipeline.shared.image(for: ImageRequest(url: url, priority: .high))
            guard let self, let cell, let actual = self.collectionView.indexPath(for: cell), self.app(at: actual)?.objectID == id else { return }
            banner?.iconImageView.image = image
            banner?.iconImageView.isIndicatingActivity = false
        }
        return cell
    }

    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView
    {
        let section = Section(rawValue: indexPath.section)
        
        switch kind
        {
        case ElementKind.sourceHeader.rawValue:
            let headerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! IconButtonCollectionReusableView
            
            let sourceID = shelves[indexPath.section - 3].source
            let buttons = [headerView.iconButton, headerView.titleButton]
            guard let source = self.source(with: sourceID) else {
                headerView.titleButton.setTitle(NSLocalizedString("Source unavailable", comment: ""), for: .normal)
                headerView.iconButton.setImage(nil, for: .normal)
                for button in buttons {
                    button.removeAction(identifiedBy: .showSourceDetails, for: .primaryActionTriggered)
                    button.isEnabled = false
                }
                return headerView
            }
            for button in buttons { button.isEnabled = true }
            var content = UIListContentConfiguration.plainHeader()
            content.text = source.name
            content.textProperties.numberOfLines = 1
            
            content.directionalLayoutMargins.leading = 0
            content.imageToTextPadding = 8
            content.imageProperties.reservedLayoutSize = CGSize(width: 26, height: 26)
            content.imageProperties.maximumSize = CGSize(width: 26, height: 26)
            content.imageProperties.cornerRadius = 13
            
            UIView.performWithoutAnimation {
                headerView.titleButton.setTitle(content.text, for: .normal)
                headerView.titleButton.layoutIfNeeded()
            }
            
            headerView.iconButton.backgroundColor = source.effectiveTintColor?.adjustedForDisplay
            headerView.iconButton.setImage(nil, for: .normal)
            
            if let iconURL = source.effectiveIconURL
            {
                BrowseArtworkWarmer.shared.prioritizeVisible(iconURL, owner: artworkOwner)
                if let cached = ImagePipeline.shared.cache[iconURL] {
                    headerView.iconButton.backgroundColor = .white
                    headerView.iconButton.setImage(cached.image, for: .normal)
                } else {
                    Task { @MainActor [weak self, weak headerView] in
                        guard let image = try? await ImagePipeline.shared.image(for: ImageRequest(url: iconURL, priority: .high)), let self, let headerView, self.collectionView.supplementaryView(forElementKind: kind, at: indexPath) === headerView, self.shelves.indices.contains(indexPath.section - 3), self.shelves[indexPath.section - 3].source == sourceID,
                              self.source(with: sourceID)?.effectiveIconURL == iconURL else { return }
                        headerView.iconButton.backgroundColor = .white
                        headerView.iconButton.setImage(image, for: .normal)
                    }
                }
            }
            
            for button in buttons
            {
                button.removeAction(identifiedBy: .showSourceDetails, for: .primaryActionTriggered)
                
                do
                {
                    let action = UIAction(identifier: .showSourceDetails) { [weak self] _ in
                        guard let self, let source = self.source(with: sourceID) else { return }
                        self.showSourceDetails(for: source)
                    }
                    button.addAction(action, for: .primaryActionTriggered)
                }
            }
            
            return headerView
            
        case ElementKind.sectionHeader.rawValue:
            // Regular section header
            
            let headerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! UICollectionViewListCell
            
            #if !os(tvOS)
            var content: UIListContentConfiguration = .prominentInsetGroupedHeader()
            #else
            var content: UIListContentConfiguration = .groupedHeader()
            #endif
            
            switch section
            {
            case .recentlyUpdated: content.text = NSLocalizedString("New & Updated", comment: "")
            case .categories: content.text = NSLocalizedString("Categories", comment: "")
            case .featuredHeader: content.text = NSLocalizedString("Featured", comment: "")
            default: break
            }
            
            content.textProperties.color = .themeText
            headerView.backgroundConfiguration = .clear()
            content.directionalLayoutMargins.leading = .zero
            content.directionalLayoutMargins.trailing = .zero
            
            headerView.contentConfiguration = content
            return headerView
            
        case ElementKind.button.rawValue where section.isFeaturedAppsSection:
            let buttonView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! ButtonCollectionReusableView
            
            let sourceID = shelves[indexPath.section - 3].source
            guard self.source(with: sourceID) != nil else {
                buttonView.button.removeAction(identifiedBy: .showAllApps, for: .primaryActionTriggered)
                buttonView.button.isHidden = true
                return buttonView
            }
            buttonView.button.isHidden = false
            buttonView.tintColor = .themeSecondary
            
            buttonView.button.setTitle(NSLocalizedString("See All", comment: ""), for: .normal)
            let font = UIFont.preferredFont(forTextStyle: .body)
            var config = UIButton.Configuration.plain()
            config.cornerStyle = .fixed
            config.background.cornerRadius = 0
            config.contentInsets = .zero
            config.baseForegroundColor = buttonView.tintColor
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = font
                return outgoing
            }
            config.background.backgroundColor = .clear
            config.background.visualEffect = nil
            buttonView.button.configuration = config
            // Keep the button transparent in every state; the highlighted/hovered state was drawing a grey square behind "See All".
            buttonView.button.configurationUpdateHandler = { button in
                guard var updated = button.configuration else { return }
                updated.background.backgroundColor = .clear
                updated.background.visualEffect = nil
                button.configuration = updated
            }
            buttonView.button.backgroundColor = .clear
            buttonView.button.isPointerInteractionEnabled = false
            buttonView.backgroundColor = .clear
            
            buttonView.button.removeAction(identifiedBy: .showAllApps, for: .primaryActionTriggered)
            
            do
            {
                let action = UIAction(identifier: .showAllApps) { [weak self] _ in
                    guard let self, let source = self.source(with: sourceID) else { return }
                    self.showAllApps(for: source)
                }
                buttonView.button.addAction(action, for: .primaryActionTriggered)
            }
            
            return buttonView
            
        default: return UICollectionReusableView(frame: .zero)
        }
    }
    
    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        updateArtworkLookahead()
        if indexPath.section >= 3 + max(0, shelves.count - 2) {
            DispatchQueue.main.async { [weak self] in self?.maybeLoadMore() }
        }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if indexPath.section == 1, categories.indices.contains(indexPath.item) {
            performSegue(withIdentifier: "showBrowseViewController", sender: categories[indexPath.item])
        } else if let app = app(at: indexPath) {
            navigationController?.pushViewController(AppViewController.makeAppViewController(app: app), animated: true)
        } else if shelves.indices.contains(indexPath.section - 3), shelves[indexPath.section - 3].apps.isEmpty {
            // Only the explicit empty-shelf cell is a shortcut to the source.
            guard let source = self.source(with: shelves[indexPath.section - 3].source) else { return }
            showAllApps(for: source)
        }
    }

}

extension FeaturedViewController: UISearchResultsUpdating
{
    func updateSearchResults(for searchController: UISearchController)
    {
        let text = BrowseCatalogSearch.normalizedText(searchController.searchBar.text)
        guard text != globalSearchText else { return }
        globalSearchText = text
        self.searchBrowseViewController?.searchPredicate = BrowseCatalogSearch.predicate(for: text)
    }
}


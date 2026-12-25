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
    // Browse's storyboard root. Store only the current shelf page, never a live FRC over the whole catalog.
    private static let pageSize = 6
    private struct PageIDs: @unchecked Sendable {
        // NSManagedObjectID is thread-safe; no NSManagedObject ever crosses contexts.
        let recent: [NSManagedObjectID]
        let categories: [String]
        let shelves: [(NSManagedObjectID, [NSManagedObjectID])]
        let hasNext: Bool
    }
    private var recent: [StoreApp] = []
    private var categories: [StoreCategory] = []
    private var shelves: [(source: Source, apps: [StoreApp])] = []
    private var page = 0
    private var hasNext = false
    private var loading = false
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var updates: AnyCancellable?
    private var needsRefresh = true
    private var appeared = false
    private lazy var reader = DatabaseManager.shared.persistentContainer.newBackgroundContext()
    private lazy var nextSourcePageItem = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), style: .plain, target: self, action: #selector(nextShelfPage))
    private lazy var previousSourcePageItem = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(previousShelfPage))
    private let spinner = UIActivityIndicatorView(style: .medium)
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
        previousSourcePageItem.accessibilityLabel = NSLocalizedString("Previous sources", comment: "")
        nextSourcePageItem.accessibilityLabel = NSLocalizedString("Next sources", comment: "")
        spinner.hidesWhenStopped = true
        self.collectionView.backgroundView = spinner
        self.updatePaging()
        updates = AppManager.shared.$updateSourcesResult.dropFirst().receive(on: RunLoop.main).sink { [weak self] result in
            guard let self, case .some(.success) = result else { return }
            self.needsRefresh = true
            if self.appeared { self.loadPage(self.page) }
        }
        
        self.collectionView.register(AppBannerCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.recent.rawValue)
        self.collectionView.register(LargeIconCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.category.rawValue)
        self.collectionView.register(AppCardCollectionViewCell.self, forCellWithReuseIdentifier: ReuseID.featuredApp.rawValue)
        
        self.collectionView.register(UICollectionViewListCell.self, forSupplementaryViewOfKind: ElementKind.sectionHeader.rawValue, withReuseIdentifier: ElementKind.sectionHeader.rawValue)
        self.collectionView.register(IconButtonCollectionReusableView.self, forSupplementaryViewOfKind: ElementKind.sourceHeader.rawValue, withReuseIdentifier: ElementKind.sourceHeader.rawValue)
        self.collectionView.register(ButtonCollectionReusableView.self, forSupplementaryViewOfKind: ElementKind.button.rawValue, withReuseIdentifier: ElementKind.button.rawValue)
        
        self.collectionView.backgroundColor = .altBackground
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
        
        self.navigationController?.navigationBar.tintColor = .altPrimary
        appeared = true
        if needsRefresh && !loading { loadPage(page) }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        generation = UUID()
        task?.cancel()
        task = nil
        loading = false
        needsRefresh = true
        spinner.stopAnimating()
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
    
    func updatePaging() {
        previousSourcePageItem.isEnabled = page > 0 && !loading
        nextSourcePageItem.isEnabled = hasNext && !loading
        navigationItem.rightBarButtonItems = (page > 0 || hasNext) ? [nextSourcePageItem, previousSourcePageItem] : []
    }

    @objc func nextShelfPage() { if hasNext && !loading { loadPage(page + 1) } }
    @objc func previousShelfPage() { if page > 0 && !loading { loadPage(page - 1) } }

    func loadPage(_ requested: Int) {
        task?.cancel()
        let token = UUID()
        generation = token
        loading = true
        needsRefresh = false
        updatePaging()
        spinner.startAnimating()
        let context = reader
        let pageSize = Self.pageSize
        let before = CFAbsoluteTimeGetCurrent()
        task = Task { [weak self] in
            do {
                let result: PageIDs = try await context.perform {
                    try Task.checkCancellation()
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
                    let recent = try appIDs(nil, [NSSortDescriptor(keyPath: \StoreApp.latestSupportedVersion?.date, ascending: false),
                                                  NSSortDescriptor(key: "name", ascending: true)] + tie, 10)
                    // At most one matching ID per declared category, including malformed/nil raw categories as Other.
                    var categoryNames = [String]()
                    for category in StoreCategory.allCases {
                        try Task.checkCancellation()
                        let filter = category == .other ? StoreApp.otherCategoryPredicate :
                            NSPredicate(format: "%K == %@", #keyPath(StoreApp._category), category.rawValue)
                        if try !appIDs(filter, [], 1).isEmpty { categoryNames.append(category.rawValue) }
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
                guard let self, self.generation == token else { return }
                let viewContext = DatabaseManager.shared.viewContext
                func app(_ id: NSManagedObjectID) -> StoreApp? {
                    guard let app = (try? viewContext.existingObject(with: id)) as? StoreApp,
                          !app.isDeleted, app.managedObjectContext != nil else { return nil }
                    return app
                }
                let resolvedShelves: [(source: Source, apps: [StoreApp])] = result.shelves.compactMap { entry in
                    guard let source = (try? viewContext.existingObject(with: entry.0)) as? Source,
                          !source.isDeleted, source.managedObjectContext != nil else { return nil }
                    return (source: source, apps: entry.1.compactMap(app))
                }
                // A source may disappear after the reader returned its ID. Never
                // publish an unreachable empty tail based solely on the reader's count.
                if resolvedShelves.isEmpty && requested > 0 { self.loadPage(0); return }
                self.recent = result.recent.compactMap(app)
                self.categories = result.categories.compactMap(StoreCategory.init(rawValue:))
                self.shelves = resolvedShelves
                let pageChanged = self.page != requested
                self.page = requested
                self.hasNext = result.hasNext
                self.loading = false
                self.spinner.stopAnimating()
                self.updatePaging()
                self.collectionView.reloadData()
                if pageChanged && !self.shelves.isEmpty {
                    self.collectionView.scrollToItem(at: IndexPath(item: 0, section: 3), at: .top, animated: false)
                }
                debugLog("Featured Browse page \(requested + 1): \(self.shelves.count) sources, \(CFAbsoluteTimeGetCurrent() - before)s")
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == token else { return }
                self.loading = false
                self.needsRefresh = true
                self.spinner.stopAnimating()
                self.updatePaging()
                let toast = ToastView(error: error)
                toast.show(in: self)
            }
        }
    }

    func app(at indexPath: IndexPath) -> StoreApp? {
        let app: StoreApp
        if indexPath.section == 0 {
            guard recent.indices.contains(indexPath.item) else { return nil }
            app = recent[indexPath.item]
        } else {
            let index = indexPath.section - 3
            guard shelves.indices.contains(index), shelves[index].apps.indices.contains(indexPath.item) else { return nil }
            app = shelves[index].apps[indexPath.item]
        }
        return !app.isDeleted && app.managedObjectContext != nil ? app : nil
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
            background.backgroundColor = category.tintColor
            background.cornerRadius = 16
            cell.backgroundConfiguration = background
            return cell
        }
        guard let app = self.app(at: path) else {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "EmptyShelf", for: path) as! UICollectionViewListCell
            var content = UIListContentConfiguration.cell()
            content.text = NSLocalizedString("No visible apps in this source", comment: "")
            cell.contentConfiguration = content
            return cell
        }
        let cell: UICollectionViewCell
        let banner: AppBannerView
        if path.section == 0 {
            let recentCell = cv.dequeueReusableCell(withReuseIdentifier: ReuseID.recent.rawValue, for: path) as! AppBannerCollectionViewCell
            recentCell.tintColor = app.tintColor
            recentCell.contentView.preservesSuperviewLayoutMargins = false
            recentCell.contentView.layoutMargins = .zero
            banner = recentCell.bannerView
            banner.button.isIndicatingActivity = false
            banner.configure(for: app)
            if let date = app.latestSupportedVersion?.date {
                banner.subtitleLabel.text = Date().relativeDateString(since: date, dateFormatter: Date.mediumDateFormatter)
            }
            cell = recentCell
        } else {
            let card = cv.dequeueReusableCell(withReuseIdentifier: ReuseID.featuredApp.rawValue, for: path) as! AppCardCollectionViewCell
            card.configure(for: app)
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
        Task { @MainActor [weak self, weak cell, weak banner] in
            let image = try? await ImagePipeline.shared.image(for: url)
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
            
            let source = shelves[indexPath.section - 3].source
            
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
                Task { @MainActor [weak self, weak headerView] in
                    guard let image = try? await ImagePipeline.shared.image(for: iconURL), let self, let headerView, self.collectionView.supplementaryView(forElementKind: kind, at: indexPath) === headerView, self.shelves.indices.contains(indexPath.section - 3), self.shelves[indexPath.section - 3].source.objectID == source.objectID else { return }
                    headerView.iconButton.backgroundColor = .white
                    headerView.iconButton.setImage(image, for: .normal)
                }
            }
            
            let buttons = [headerView.iconButton, headerView.titleButton]
            for button in buttons
            {
                button.removeAction(identifiedBy: .showSourceDetails, for: .primaryActionTriggered)
                
                do
                {
                    let action = UIAction(identifier: .showSourceDetails) { [weak self] _ in
                        self?.showSourceDetails(for: source)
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
            
            content.directionalLayoutMargins.leading = .zero
            content.directionalLayoutMargins.trailing = .zero
            
            headerView.contentConfiguration = content
            return headerView
            
        case ElementKind.button.rawValue where section.isFeaturedAppsSection:
            let buttonView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! ButtonCollectionReusableView
            
            let source = shelves[indexPath.section - 3].source
            
            buttonView.tintColor = source.effectiveTintColor?.adjustedForDisplay ?? .altPrimary
            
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
                    self?.showAllApps(for: source)
                }
                buttonView.button.addAction(action, for: .primaryActionTriggered)
            }
            
            return buttonView
            
        default: return UICollectionReusableView(frame: .zero)
        }
    }
    
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if indexPath.section == 1, categories.indices.contains(indexPath.item) {
            performSegue(withIdentifier: "showBrowseViewController", sender: categories[indexPath.item])
        } else if let app = app(at: indexPath) {
            navigationController?.pushViewController(AppViewController.makeAppViewController(app: app), animated: true)
        } else if shelves.indices.contains(indexPath.section - 3), shelves[indexPath.section - 3].apps.isEmpty {
            // Only the explicit empty-shelf cell is a shortcut to the source.
            showAllApps(for: shelves[indexPath.section - 3].source)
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


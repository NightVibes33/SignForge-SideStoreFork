//
//  BrowseViewController.swift
//  AltStore
//
//  Created by Riley Testut on 7/15/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import Combine
@preconcurrency import CoreData
@preconcurrency import Nuke
@preconcurrency import Network

class BrowseViewController: UICollectionViewController, UISearchResultsUpdating
{
    // Nil == Show apps from all sources.
    let source: Source?
    
    private(set) var category: StoreCategory? {
        didSet {
            self.updateDataSource()
        }
    }
    
    var searchPredicate: NSPredicate? {
        didSet {
            // The Featured landing screen owns the global search controller.
            self.loadCatalogPage(reset: true, debounce: true)
        }
    }
    
    private lazy var dataSource = self.makeDataSource()
    private lazy var placeholderView = PlaceholderView(frame: .zero)
    
    private var sortButton: UIBarButtonItem?
    private let pageSize = 48
    private var pageCursor = CatalogScrollCursor<NSManagedObjectID>()
    private var catalogLoading: Bool { pageCursor.isLoading }
    private var appeared = false
    private var insertingRows = false
    private var pendingReset = false
    private var needsCatalogRefresh = false
    private var userRequestedRefresh = false
    private lazy var retryButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle(NSLocalizedString("Retry", comment: ""), for: .normal)
        button.addTarget(self, action: #selector(retryCatalog), for: .primaryActionTriggered)
        button.isHidden = true
        return button
    }()
    private var catalogError: Error?
    private var catalogTask: Task<Void, Never>?
    private var titleIconURL: URL?
    private var titleIconTask: Task<Void, Never>?
    private let artworkOwner = UUID()
    private var lastArtworkAnchor: Int?
    private var inlineSearchText: String?
    private var inlineSearchPredicate: NSPredicate?
    private lazy var catalogContext = DatabaseManager.shared.persistentContainer.newBackgroundContext()
    
    // Checks at most one page against today's store, never the scroll session's pinned snapshot.
    private lazy var liveCatalogContext = DatabaseManager.shared.persistentContainer.newBackgroundContext()

    private var preferredAppSorting: AppSorting = UserDefaults.standard.preferredAppSorting
    
    private var cancellables = Set<AnyCancellable>()
    
    private var titleStackView: UIStackView!
    private var titleSourceIconView: AppIconImageView!
    private var titleCategoryIconView: UIImageView!
    private var titleLabel: UILabel!
    
    init?(source: Source?, coder: NSCoder)
    {
        self.source = source
        self.category = nil
        
        super.init(coder: coder)
    }
    
    init?(category: StoreCategory?, coder: NSCoder)
    {
        self.source = nil
        self.category = category
        
        super.init(coder: coder)
    }
    
    required init?(coder: NSCoder)
    {
        self.source = nil
        self.category = nil
        
        super.init(coder: coder)
    }
    
    // Estimated sizes avoid configuring offscreen app cards during the initial layout.
    private let estimatedCardHeight: CGFloat = 340
    
    @IBOutlet private var sourcesBarButtonItem: UIBarButtonItem!
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        
        self.collectionView.backgroundColor = .themeBackground
        self.placeholderView.textLabel.textColor = .themeText
        self.placeholderView.detailTextLabel.textColor = .themeSecondaryText
        self.retryButton.tintColor = .themePrimary
        self.collectionView.alwaysBounceVertical = true
        
        #if !os(tvOS)
        let searchController = UISearchController(searchResultsController: nil)
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        self.navigationItem.searchController = searchController
        #endif

        self.collectionView.register(AppCardCollectionViewCell.self, forCellWithReuseIdentifier: CellContentGenericCellIdentifier)
        self.collectionView.register(UICollectionViewListCell.self, forCellWithReuseIdentifier: "UnavailableApp")
        placeholderView.stackView.addArrangedSubview(retryButton)
        self.collectionView.register(BrowseCatalogPageFooter.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: "BrowseCatalogPageFooter")
        
        self.collectionView.dataSource = self.dataSource
        // Visible cells load their icons; never prefetch an unbounded catalog.
        self.collectionView.prefetchDataSource = nil
        self.dataSource.contentView = self.collectionView
        
        let collectionViewLayout = self.collectionViewLayout as! UICollectionViewFlowLayout
        collectionViewLayout.minimumLineSpacing = 30
        self.updateEstimatedCardSize()
        
        #if !os(tvOS)
        self.registerForPreviewing(with: self, sourceView: self.collectionView)
        
        let refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in
            self?.updateSources()
        })
        self.collectionView.refreshControl = refreshControl
        #endif
        
        #if !os(tvOS)
        if self.category != nil, #available(iOS 16, *)
        {
            let categoriesMenu = UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    guard let self else { completion([]); return }
                    Task { @MainActor [weak self] in
                        guard let self else { completion([]); return }
                        let actions = await self.makeCategoryActions()
                        completion(actions)
                    }
                }
            ])
            
            self.navigationItem.titleMenuProvider = { _ in categoriesMenu }
        }
        #endif
        
        self.titleSourceIconView = AppIconImageView(style: .circular)
        
        self.titleCategoryIconView = UIImageView(frame: .zero)
        self.titleCategoryIconView.contentMode = .scaleAspectFit
        
        self.titleLabel = UILabel()
        self.titleLabel.textColor = .themeText
        self.titleLabel.font = UIFont.preferredFont(forTextStyle: .headline)
        
        self.titleStackView = UIStackView(arrangedSubviews: [self.titleSourceIconView, self.titleCategoryIconView, self.titleLabel])
        self.titleStackView.spacing = 4
        self.titleStackView.translatesAutoresizingMaskIntoConstraints = false
        
        #if !os(tvOS)
        self.navigationItem.largeTitleDisplayMode = .never
        
        if #available(iOS 16, *)
        {
            self.navigationItem.preferredSearchBarPlacement = .automatic
        }
        #endif
        
        self.prepareAppSorting()
        
        self.preparePipeline()
        
        NSLayoutConstraint.activate([
            // Source icon = equal width and height
            self.titleSourceIconView.heightAnchor.constraint(equalToConstant: 26),
            self.titleSourceIconView.widthAnchor.constraint(equalTo: self.titleSourceIconView.heightAnchor),
            
            // Category icon = constant height, variable widths
            self.titleCategoryIconView.heightAnchor.constraint(equalToConstant: 26)
        ])
        
        self.updateDataSource()
    }

    deinit {
        catalogTask?.cancel()
        titleIconTask?.cancel()
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = BrowseCatalogSearch.normalizedText(searchController.searchBar.text)
        guard text != inlineSearchText else { return }
        inlineSearchText = text
        inlineSearchPredicate = BrowseCatalogSearch.predicate(for: text)
        self.loadCatalogPage(reset: true, debounce: true)
    }

    override func viewDidLayoutSubviews()
    {
        super.viewDidLayoutSubviews()
        self.updateEstimatedCardSize()
    }
    
    override func viewWillAppear(_ animated: Bool)
    {
        super.viewWillAppear(animated)
        self.update()
        // Preserve the accumulated rows and their scroll position after opening an app.
        if needsCatalogRefresh { self.loadCatalogPage(reset: true) }
        else if !catalogLoading && pageCursor.nextPage == 0 { self.loadCatalogPage(reset: false) }
        else if !insertingRows { self.collectionView.reloadData() }
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        BrowseArtworkWarmer.shared.activate(artworkOwner)
        updateArtworkLookahead()
        maybeLoadMore()
    }

    override func viewDidDisappear(_ animated: Bool)
    {
        super.viewDidDisappear(animated)
        appeared = false
        BrowseArtworkWarmer.shared.deactivate(artworkOwner)
        lastArtworkAnchor = nil
        catalogTask?.cancel()
        pageCursor.cancelRequest()
        updateScrollStatus()
        self.navigationController?.navigationBar.tintColor = nil
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // UIScrollViewDelegate's scroll callback is optional. The UIKit
        // superclass does not necessarily implement it; do not forward to super.
        maybeLoadMore()
        updateArtworkLookahead()
    }
}

private extension BrowseViewController
{
    func preparePipeline()
    {
        AppManager.shared.$updateSourcesResult
            .dropFirst()
            .receive(on: RunLoop.main) // Delay to next run loop so we receive _current_ value (not previous value).
            .sink { [weak self] result in
                guard let self else { return }
                if case .some(.success) = result {
                    if self.userRequestedRefresh { return }
                    self.needsCatalogRefresh = true
                    // Do not unexpectedly discard the accumulated list during a background
                    // refresh. Explicit pull-to-refresh and re-entry adopt the new generation.
                    if self.dataSource.items.isEmpty && !self.catalogLoading {
                        self.loadCatalogPage(reset: true)
                    }
                } else { self.update() }
            }
            .store(in: &self.cancellables)
    }
    
    // Only update the estimate when the available width changes (e.g. rotation).
    func updateEstimatedCardSize()
    {
        guard let layout = self.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let insets = self.view.layoutMargins.left + self.view.layoutMargins.right
        let width = floor(self.collectionView.bounds.width - insets)
        guard width > 0 else { return }
        let estimate = CGSize(width: width, height: self.estimatedCardHeight)
        if layout.estimatedItemSize != estimate {
            layout.estimatedItemSize = estimate
            layout.invalidateLayout()
        }
    }

    // Build a single bounded SQL query. Only object IDs cross queues.
    func makeFetchRequest(page: Int) -> NSFetchRequest<NSManagedObjectID>
    {
        let fetchRequest = NSFetchRequest<NSManagedObjectID>(entityName: "StoreApp")
        fetchRequest.resultType = .managedObjectIDResultType
        fetchRequest.includesPendingChanges = false
        fetchRequest.fetchLimit = self.pageSize + 1
        fetchRequest.fetchOffset = page * self.pageSize

        var predicates = [StoreApp.visibleAppsPredicate]
        if let source = self.source {
            predicates.append(NSPredicate(format: "%K == %@", #keyPath(StoreApp._source), source.objectID))
        } else if let category = self.category {
            let categoryPredicate = switch category {
            case .other: StoreApp.otherCategoryPredicate
            default: NSPredicate(format: "%K == %@", #keyPath(StoreApp._category), category.rawValue)
            }
            predicates.append(categoryPredicate)
        }
        if let predicate = self.searchPredicate { predicates.append(predicate) }
        if let predicate = self.inlineSearchPredicate { predicates.append(predicate) }
        fetchRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)

        var sortDescriptors = [NSSortDescriptor(keyPath: \StoreApp.name, ascending: true),
                               NSSortDescriptor(keyPath: \StoreApp.bundleIdentifier, ascending: true),
                               NSSortDescriptor(keyPath: \StoreApp.sourceIdentifier, ascending: true)]
        
        switch self.preferredAppSorting
        {
        case .default:
            let descriptor = NSSortDescriptor(keyPath: \StoreApp.sortIndex, ascending: self.preferredAppSorting.isAscending)
            sortDescriptors.insert(descriptor, at: 0)
            
        case .name:
            // Already sorting by name, no need to prepend additional sort descriptor.
            break
            
        case .developer:
            let descriptor = NSSortDescriptor(keyPath: \StoreApp.developerName, ascending: self.preferredAppSorting.isAscending)
            sortDescriptors.insert(descriptor, at: 0)
            
        case .lastUpdated:
            let descriptor = NSSortDescriptor(keyPath: \StoreApp.latestSupportedVersion?.date, ascending: self.preferredAppSorting.isAscending)
            sortDescriptors.insert(descriptor, at: 0)
        }
        
        fetchRequest.sortDescriptors = sortDescriptors
        
        return fetchRequest
    }
    
    func makeDataSource() -> ArrayCollectionViewDataSource<NSManagedObjectID>
    {
        let dataSource = ArrayCollectionViewDataSource<NSManagedObjectID>(items: [])
        dataSource.proxy = self
        dataSource.placeholderView = self.placeholderView
        dataSource.cellIdentifierHandler = { [weak self] path in
            self?.availableApp(at: path) == nil ? "UnavailableApp" : CellContentGenericCellIdentifier
        }
        dataSource.cellConfigurationHandler = { [weak self] (cell, id, indexPath) in
            guard let self else { return }
            if let unavailable = cell as? UICollectionViewListCell {
                var content = UIListContentConfiguration.cell()
                content.textProperties.color = .themeSecondaryText
                content.text = NSLocalizedString("App no longer available", comment: "")
                unavailable.contentConfiguration = content
                return
            }
            guard let app = self.availableApp(with: id), let cell = cell as? AppCardCollectionViewCell else { return }
            cell.usesBrowseSelfSizing = true
            cell.applyHorizontalMargins(from: self.view)
            cell.configure(for: app, showSourceIcon: self.source == nil, showsFavorite: true)
            cell.bannerView.iconImageView.image = nil
            cell.bannerView.iconImageView.isIndicatingActivity = true
            cell.bannerView.button.addTarget(self, action: #selector(BrowseViewController.performAppAction(_:)), for: .primaryActionTriggered)
            cell.bannerView.button.activityIndicatorView.style = .medium
            cell.bannerView.button.activityIndicatorView.color = .white
            cell.tintColor = .themePrimary
            cell.browseIconTask?.cancel()
            cell.browseIconTask = nil
            let objectID = app.objectID
            let iconURL = app.iconURL
            BrowseArtworkWarmer.shared.prioritizeVisible(iconURL, owner: self.artworkOwner)
            // A decoded cache hit is ready synchronously. Do not flash a spinner.
            if let cached = ImagePipeline.shared.cache[iconURL] {
                cell.bannerView.iconImageView.image = cached.image
                cell.bannerView.iconImageView.isIndicatingActivity = false
                return
            }
            cell.browseIconTask = Task { @MainActor [weak self, weak cell] in
                let image = try? await ImagePipeline.shared.image(for: ImageRequest(url: iconURL, priority: .high))
                guard !Task.isCancelled, let self, let cell,
                      let current = self.collectionView.indexPath(for: cell),
                      self.dataSource.isValidIndexPath(current),
                      self.dataSource.item(at: current) == objectID else { return }
                cell.bannerView.iconImageView.isIndicatingActivity = false
                cell.bannerView.iconImageView.image = image
            }
        }
        return dataSource
    }

    func updateDataSource()
    {
        self.loadCatalogPage(reset: true)
    }

    func loadCatalogPage(reset: Bool, debounce: Bool = false)
    {
        guard isViewLoaded else { return }
        if insertingRows {
            if reset { pendingReset = true }
            return
        }
        if reset {
            BrowseArtworkWarmer.shared.clear(artworkOwner)
            lastArtworkAnchor = nil
            catalogTask?.cancel()
            pageCursor = CatalogScrollCursor()
        }
        guard let requestToken = pageCursor.begin() else { return }
        if reset {
            needsCatalogRefresh = false
            self.dataSource.items = []
            collectionView.setContentOffset(
                CGPoint(x: collectionView.contentOffset.x, y: -collectionView.adjustedContentInset.top), animated: false)
        }
        let requested = pageCursor.nextPage
        catalogError = nil
        updateScrollStatus()
        update()

        let request = makeFetchRequest(page: requested)
        let context = catalogContext
        let liveContext = liveCatalogContext
        let pageSize = self.pageSize
        let began = CFAbsoluteTimeGetCurrent()
        catalogTask = Task { [weak self] in
            do {
                if debounce { try await Task.sleep(nanoseconds: 250_000_000) }
                try Task.checkCancellation()
                let ids = try await context.perform {
                    // Offset consistency: pin a single SQLite generation per scroll session.
                    // Starting a fresh session replaces the old pin, including after refresh.
                    if requested == 0 {
                        context.reset()
                        try context.setQueryGenerationFrom(.current)
                    }
                    return try context.fetch(request)
                }
                try Task.checkCancellation()
                let candidates = Array(ids.prefix(pageSize))
                let liveIDs = try await liveContext.perform {
                    try existingCatalogIDs(candidates, in: liveContext)
                }
                try Task.checkCancellation()
                guard let self, self.pageCursor.owns(requestToken) else { return }
                guard let additions = self.pageCursor.accept(requestToken, ids: liveIDs, hasMore: ids.count > pageSize) else { return }
                if !self.pageCursor.hasMore {
                    releaseCatalogReadSnapshot(context)
                }
                let initialCount = self.dataSource.items.count
                if !additions.isEmpty {
                    let combined = self.dataSource.items + additions
                    if initialCount == 0 {
                        self.dataSource.items = combined
                    } else {
                        let paths = additions.indices.map { IndexPath(item: initialCount + $0, section: 0) }
                        self.insertingRows = true
                        UIView.performWithoutAnimation {
                            self.collectionView.performBatchUpdates({
                                self.dataSource.setItems(combined, with: [])
                                self.collectionView.insertItems(at: paths)
                            }) { [weak self] _ in
                                guard let self else { return }
                                self.insertingRows = false
                                if self.pendingReset {
                                    self.pendingReset = false
                                    self.loadCatalogPage(reset: true)
                                } else {
                                    self.maybeLoadMore()
                                }
                            }
                        }
                    }
                }
                self.updateScrollStatus()
                self.update()
                // A page containing only deleted/duplicate IDs still advanced the SQL cursor.
                // Permit the next bounded read if the viewport is still near the end.
                DispatchQueue.main.async { [weak self] in
                    self?.maybeLoadMore()
                    self?.updateArtworkLookahead()
                }
                debugLog("Browse appended \(additions.count) apps in \(CFAbsoluteTimeGetCurrent() - began) seconds")
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.pageCursor.reject(requestToken) else { return }
                self.catalogError = error
                self.updateScrollStatus()
                self.update()
                if !self.dataSource.items.isEmpty { ToastView(error: error).show(in: self) }
                debugLog("Browse page fetch failed: \(error.localizedDescription)")
            }
        }
    }

    func updateArtworkLookahead() {
        guard appeared, isViewLoaded else { return }
        let items = dataSource.items
        let visible = collectionView.indexPathsForVisibleItems
            .filter { $0.section == 0 }.map(\.item)
        let anchor = visible.min()
        let forward = anchor.map { $0 >= (lastArtworkAnchor ?? $0) } ?? true
        if let anchor { lastArtworkAnchor = anchor }
        let indices = ArtworkLookahead.rows(count: items.count, visible: visible, forward: forward)
        let ids = indices.map { items[$0] }
        BrowseArtworkWarmer.shared.update(artworkOwner, apps: ids, sources: [])
    }

    func maybeLoadMore() {
        guard appeared, !catalogLoading, !insertingRows, catalogError == nil, pageCursor.hasMore,
              collectionView.bounds.height > 0 else { return }
        // UIKit's contentSize can lag a just-inserted batch. Also require a
        // visible item near the tail to prevent an accidental eager catalog scan.
        if !dataSource.items.isEmpty {
            let count = dataSource.items.count
            guard collectionView.indexPathsForVisibleItems.contains(where: { $0.item >= max(0, count - 6) }) else { return }
        }
        let remaining = collectionView.contentSize.height
            - (collectionView.contentOffset.y + collectionView.bounds.height - collectionView.adjustedContentInset.bottom)
        if remaining <= max(600, collectionView.bounds.height * 1.25) {
            loadCatalogPage(reset: false)
        }
    }

    @objc func retryCatalog() {
        guard !catalogLoading else { return }
        loadCatalogPage(reset: false)
    }

    func updateScrollStatus()
    {
        retryButton.isHidden = catalogLoading || catalogError == nil
        if isViewLoaded {
            for case let footer as BrowseCatalogPageFooter in collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
                configureFooter(footer)
            }
        }
    }

    func configureFooter(_ footer: BrowseCatalogPageFooter) {
        footer.configure(loading: catalogLoading, error: catalogError != nil, hasMore: pageCursor.hasMore)
        footer.onRetry = { [weak self] in self?.retryCatalog() }
    }

    func updateSources()
    {
        userRequestedRefresh = true
        AppManager.shared.updateAllSources { result in
            // AppManager may publish and call completion in the same run loop. Keep
            // explicit refresh handling here instead of relying on publisher ordering.
            if case .success = result {
                self.loadCatalogPage(reset: true)
            }
            // Allow the publisher's enqueued event to see this as explicit.
            DispatchQueue.main.async { [weak self] in self?.userRequestedRefresh = false }
            #if !os(tvOS)
            self.collectionView.refreshControl?.endRefreshing()
            #endif
            
            guard case .failure(let error) = result else { return }
            
            // An empty catalog is often exactly why the user pulled to refresh.
            // Report this explicit action's failure instead of silently leaving “No Apps”.
            let toastView = ToastView(error: error)
            toastView.addTarget(nil, action: #selector(TabBarController.presentSources), for: .touchUpInside)
            toastView.show(in: self)
        }
    }
    
    func update()
    {
        if catalogLoading {
            self.placeholderView.textLabel.isHidden = true
            self.placeholderView.detailTextLabel.isHidden = false
            self.placeholderView.detailTextLabel.text = NSLocalizedString("Loading…", comment: "")
            self.placeholderView.activityIndicatorView.startAnimating()
        } else if let error = catalogError {
            self.placeholderView.textLabel.isHidden = false
            self.placeholderView.detailTextLabel.isHidden = false
            self.placeholderView.textLabel.text = NSLocalizedString("Unable to Fetch Apps", comment: "")
            self.placeholderView.detailTextLabel.text = error.localizedDescription
            self.placeholderView.activityIndicatorView.stopAnimating()
        } else {
            self.placeholderView.textLabel.text = NSLocalizedString("No Apps", comment: "")
            self.placeholderView.textLabel.isHidden = false
            let isSearching = self.searchPredicate != nil || self.inlineSearchPredicate != nil
            self.placeholderView.detailTextLabel.isHidden = !isSearching
            self.placeholderView.detailTextLabel.text = NSLocalizedString("Please make sure your spelling is correct, or try searching for another app.", comment: "")
            self.placeholderView.activityIndicatorView.stopAnimating()
        }

        let tintColor: UIColor
        
        if let source = self.source, source.isDeleted || source.managedObjectContext == nil {
            tintColor = .altPrimary
            clearTitleIcon()
            self.title = NSLocalizedString("Source unavailable", comment: "")
            self.titleSourceIconView.isHidden = true
            self.titleCategoryIconView.isHidden = true
        }
        else if let source = self.source
        {
            tintColor = source.effectiveTintColor?.adjustedForDisplay ?? .altPrimary
            
            self.title = source.name
                        
            self.titleSourceIconView.isHidden = false
            self.titleCategoryIconView.isHidden = true
            self.updateTitleIcon(url: source.effectiveIconURL, tint: tintColor)
        }
        else if let category = self.category
        {
            tintColor = category.tintColor
            
            self.title = category.localizedName
            
            let image = UIImage(systemName: category.filledSymbolName)?.withTintColor(tintColor, renderingMode: .alwaysOriginal)
            self.titleCategoryIconView.image = image
            self.titleCategoryIconView.isHidden = false
            
            self.titleSourceIconView.isHidden = true
        }
        else
        {
            tintColor = .altPrimary
            
            self.title = NSLocalizedString("Browse", comment: "")
            
            self.titleSourceIconView.isHidden = true
            self.titleCategoryIconView.isHidden = true
        }
        
        self.titleLabel.text = self.title
        self.titleStackView.sizeToFit()
        self.navigationItem.titleView = self.titleStackView
        
        // Source and category artwork keep their identity; controls follow the user's palette.
        self.view.tintColor = .themePrimary
        
        #if !os(tvOS)
        let appearance = NavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundColor = .themeNavigation
        appearance.configureWithTintColor(.themePrimary)
        
        let edgeAppearance = appearance.copy()
        // The top of Browse must use the selected navigation surface too.
        edgeAppearance.backgroundColor = .themeNavigation
        
        self.navigationItem.standardAppearance = appearance
        self.navigationItem.scrollEdgeAppearance = edgeAppearance
        #endif
        
        // Necessary to tint UISearchController's inline bar button.
        self.navigationController?.navigationBar.tintColor = .themePrimary
        
        if let sortButton
        {
            sortButton.image = sortButton.image?.withRenderingMode(.alwaysTemplate)
            sortButton.tintColor = .themePrimary
        }
    }
    
    func clearTitleIcon() {
        titleIconTask?.cancel()
        titleIconTask = nil
        titleIconURL = nil
        titleSourceIconView.image = nil
    }

    func updateTitleIcon(url: URL?, tint: UIColor) {
        if titleIconURL != url { clearTitleIcon() }
        guard let url else {
            titleSourceIconView.backgroundColor = tint
            return
        }
        // Appends call update() twice. Do not reset the white background of an
        // already loaded image, or start another request while the first is pending.
        guard titleSourceIconView.image == nil else { return }
        titleSourceIconView.backgroundColor = tint
        guard titleIconTask == nil else { return }
        titleIconURL = url
        titleIconTask = Task { @MainActor [weak self] in
            let image = try? await ImagePipeline.shared.image(for: url)
            guard !Task.isCancelled, let self, self.titleIconURL == url else { return }
            self.titleIconTask = nil
            guard let image else { return }
            self.titleSourceIconView.image = image
            self.titleSourceIconView.backgroundColor = .white
        }
    }

    func makeCategoryActions() async -> [UIAction]
    {
        let handler = { [weak self] (category: StoreCategory) in
            self?.category = category
        }

        do
        {
            let context = self.catalogContext
            // Execute the DISTINCT and collapse unknown raw values on the private queue.
            // Only recognized keys cross to UIKit, never a managed object or NSDictionary.
            let rawCategories: [String] = try await context.perform {
                let key = #keyPath(StoreApp._category)
                let fetchRequest = NSFetchRequest<NSDictionary>(entityName: "StoreApp")
                fetchRequest.resultType = .dictionaryResultType
                fetchRequest.includesPendingChanges = false
                fetchRequest.returnsDistinctResults = true
                fetchRequest.propertiesToFetch = [key]
                fetchRequest.predicate = StoreApp.visibleAppsPredicate
                let rows = try context.fetch(fetchRequest)
                return Self.normalizedCategoryKeys(rows, key: key)
            }
            let categories = rawCategories.compactMap(StoreCategory.init(rawValue:))

            var sortedCategories = Set(categories).sorted(by: { $0.localizedName.localizedStandardCompare($1.localizedName) == .orderedAscending })
            if let otherIndex = sortedCategories.firstIndex(of: .other)
            {
                // Ensure "Other" is always last
                sortedCategories.move(fromOffsets: [otherIndex], toOffset: sortedCategories.count)
            }
            
            let actions = sortedCategories.map { category in
                let state: UIAction.State = (category == self.category) ? .on : .off
                let image = UIImage(systemName: category.filledSymbolName)?.withTintColor(category.tintColor, renderingMode: .alwaysOriginal)
                return UIAction(title: category.localizedName, image: image, state: state) { _ in
                    handler(category)
                }
            }
            
            return actions
        }
        catch
        {
            debugLog("Failed to fetch categories. \(error.localizedDescription)")
            
            return []
        }
    }
    
    // SQL NULL, missing fields and unknown category keys all belong to Other.
    nonisolated static func normalizedCategoryKeys(_ rows: [NSDictionary], key: String) -> [String] {
        var keys = Set<String>()
        for row in rows {
            let category = (row[key] as? String).flatMap(StoreCategory.init(rawValue:)) ?? .other
            keys.insert(category.rawValue)
        }
        return Array(keys)
    }

    func prepareAppSorting()
    {
        if self.preferredAppSorting == .default && self.source == nil
        {
            // Only allow `default` sorting if source is non-nil.
            // Otherwise, fall back to `lastUpdated` sorting.
            self.preferredAppSorting = .lastUpdated
            
            // Don't update UserDefaults unless explicitly changed by user.
            // UserDefaults.standard.preferredAppSorting = .lastUpdated
        }
        
        let children = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { return completion([]) }
            
            var sortingOptions = AppSorting.allCases
            if self.source == nil
            {
                // Only allow `default` sorting when source is non-nil.
                sortingOptions = sortingOptions.filter { $0 != .default }
            }
            
            let actions = sortingOptions.map { sorting in
                let state: UIMenuElement.State = (sorting == self.preferredAppSorting) ? .on : .off
                let action = UIAction(title: sorting.localizedName, image: nil, state: state) { action in
                    self.preferredAppSorting = sorting
                    UserDefaults.standard.preferredAppSorting = sorting // Update separately to save change.
                    
                    self.updateDataSource()
                }
                
                return action
            }
            
            completion(actions)
        }
        
        let sortMenu = UIMenu(title: NSLocalizedString("Sort by…", comment: ""), options: [.singleSelection], children: [children])
        let sortIcon = UIImage(systemName: "arrow.up.arrow.down")
        
        let sortButton = UIBarButtonItem(title: NSLocalizedString("Sort by…", comment: ""), image: sortIcon, primaryAction: nil, menu: sortMenu)
        self.sortButton = sortButton
        
        self.navigationItem.rightBarButtonItems = [sortButton]
        self.updateScrollStatus()
    }
}

private extension BrowseViewController
{
    func availableApp(at path: IndexPath) -> StoreApp? {
        guard dataSource.isValidIndexPath(path) else { return nil }
        return availableApp(with: dataSource.item(at: path))
    }

    func availableApp(with id: NSManagedObjectID) -> StoreApp? {
        guard let app = (try? DatabaseManager.shared.viewContext.existingObject(with: id)) as? StoreApp,
              !app.isDeleted, app.managedObjectContext != nil else { return nil }
        return app
    }

    @IBAction func performAppAction(_ sender: PillButton)
    {
        let point = self.collectionView.convert(sender.center, from: sender.superview)
        guard let indexPath = self.collectionView.indexPathForItem(at: point) else { return }
        
        guard let app = self.availableApp(at: indexPath) else { return }
        
        // if let installedApp = app.installedApp, !installedApp.isUpdateAvailable
        if let installedApp = app.installedApp, !installedApp.hasUpdate
        {
            self.open(installedApp)
        }
        else
        {
            let requestedID = app.objectID
            self.install(app, at: indexPath) { [weak self, weak sender] progress in
                guard let self, let sender, sender.isDescendant(of: self.collectionView) else { return }
                let point = self.collectionView.convert(sender.center, from: sender.superview)
                guard let path = self.collectionView.indexPathForItem(at: point),
                      self.availableApp(at: path)?.objectID == requestedID else { return }
                sender.progress = progress
            }
        }
    }
    
    func install(_ app: StoreApp, at indexPath: IndexPath, progressUpdateHandler: @escaping (Progress) -> Void)
    {
        InstallAppDialog.present(storeApp: app, from: self) { [weak self] in
            guard let self, !app.isDeleted, app.managedObjectContext != nil else { return }
            // PipelineRunner can complete on a detached task. Capture values on the
            // owning context now; even failure logging must not fault a StoreApp there.
            let requestedID = app.objectID
            let requestedBundleID = app.bundleIdentifier
            let previousProgress = AppManager.shared.installationProgress(for: app)
            guard previousProgress == nil else {
                previousProgress?.cancel()
                return
            }
            
            // if let installedApp = app.installedApp, installedApp.isUpdateAvailable
            if let installedApp = app.installedApp, installedApp.hasUpdate
            {
                let progress = AppManager.shared.update(installedApp, presentingViewController: self, completionHandler: finish(_:))
                progressUpdateHandler(progress)
            }
            else
            {
                let group = AppManager.shared.install(.app(app), presentingViewController: self, completionHandler: finish(_:))
                progressUpdateHandler(group.progress)
            }
            
            func finish(_ result: Result<InstalledApp, Error>)
            {
                DispatchQueue.main.async {
                    switch result
                    {
                    case .failure(let error) where error is CancellationError: break // Ignore
                    case .failure(let error):
                        let toastView = ToastView(error: error, opensLog: true)
                        toastView.show(in: self)
                        
                    case .success: debugLog("Installed app: \(requestedBundleID)")
                    }
                    
                    UIView.performWithoutAnimation {
                        if let index = self.dataSource.items.firstIndex(of: requestedID)
                        {
                            let indexPath = IndexPath(item: index, section: 0)
                            debugLog("BrowseViewController.finish: reloading item at \(indexPath)")
                            self.collectionView.reloadItems(at: [indexPath])
                        }
                        else
                        {
                            debugLog("BrowseViewController.finish: reloading section")
                            self.collectionView.reloadData()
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

extension BrowseViewController: UICollectionViewDelegateFlowLayout
{
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForFooterInSection section: Int) -> CGSize {
        guard !dataSource.items.isEmpty else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: 70)
    }

    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "BrowseCatalogPageFooter", for: indexPath) as! BrowseCatalogPageFooter
        configureFooter(footer)
        return footer
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        updateArtworkLookahead()
        if indexPath.item >= max(0, dataSource.items.count - 6) {
            DispatchQueue.main.async { [weak self] in self?.maybeLoadMore() }
        }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath)
    {
        guard let app = self.availableApp(at: indexPath) else { return }
        let appViewController = AppViewController.makeAppViewController(app: app)
        
        // Fall back to presentingViewController.navigationController in case we're being used for search results.
        let navigationController = self.navigationController ?? self.presentingViewController?.navigationController
        navigationController?.pushViewController(appViewController, animated: true)
    }
}

extension BrowseViewController: UIViewControllerPreviewingDelegate
{
    @available(iOS, deprecated: 13.0)
    func previewingContext(_ previewingContext: UIViewControllerPreviewing, viewControllerForLocation location: CGPoint) -> UIViewController?
    {
        guard
            let indexPath = self.collectionView.indexPathForItem(at: location),
            let cell = self.collectionView.cellForItem(at: indexPath)
        else { return nil }
        
        previewingContext.sourceRect = cell.frame
        
        guard let app = self.availableApp(at: indexPath) else { return nil }
        
        let appViewController = AppViewController.makeAppViewController(app: app)
        return appViewController
    }
    
    @available(iOS, deprecated: 13.0)
    func previewingContext(_ previewingContext: UIViewControllerPreviewing, commit viewControllerToCommit: UIViewController)
    {
        self.navigationController?.pushViewController(viewControllerToCommit, animated: true)
    }
}


enum BrowseCatalogSearch {
    static func normalizedText(_ input: String?) -> String? {
        let words = (input ?? "").split(whereSeparator: { $0.isWhitespace })
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    static func predicate(for text: String?) -> NSPredicate? {
        guard let text else { return nil }
        return NSPredicate.forSearching(forText: text, inValuesForKeyPaths: [
            #keyPath(StoreApp.name), #keyPath(StoreApp.subtitle),
            #keyPath(StoreApp.developerName), #keyPath(StoreApp.bundleIdentifier)
        ])
    }
}

// Caller is on the unpinned verification context's queue. Check the page in one
// store query, without realizing a page of managed objects on the main queue.
// The input contains ordered IDs from the pinned reader; the IN result is unordered.
nonisolated func existingCatalogIDs(_ candidates: [NSManagedObjectID], in context: NSManagedObjectContext) throws -> [NSManagedObjectID] {
    guard !candidates.isEmpty else { return [] }
    let request = NSFetchRequest<NSManagedObjectID>(entityName: "StoreApp")
    request.resultType = .managedObjectIDResultType
    request.includesPendingChanges = false
    request.predicate = NSPredicate(format: "SELF IN %@", candidates as NSArray)
    let present = Set(try context.fetch(request))
    return candidates.filter { present.contains($0) }
}

// Schedule release in order on the private context. Do not suspend the
// main actor between accepting the final page and updating its collection.
func releaseCatalogReadSnapshot(_ context: NSManagedObjectContext) {
    context.perform {
        context.reset()
        try? context.setQueryGenerationFrom(nil)
    }
}

// A cursor belongs to one query generation. Only object IDs/keys accumulate;
// no StoreApp objects, decoded artwork, or cell instances are retained here.
struct CatalogScrollCursor<ID: Hashable> {
    private(set) var nextPage = 0
    private(set) var hasMore = true
    private var pending: UUID?
    private var seen = Set<ID>()
    var isLoading: Bool { pending != nil }

    mutating func begin() -> UUID? {
        guard pending == nil, hasMore else { return nil }
        let token = UUID()
        pending = token
        return token
    }

    func owns(_ token: UUID) -> Bool { pending == token }

    mutating func cancelRequest() { pending = nil }

    @discardableResult
    mutating func reject(_ token: UUID) -> Bool {
        guard owns(token) else { return false }
        pending = nil
        return true
    }

    mutating func accept(_ token: UUID, ids: [ID], hasMore: Bool) -> [ID]? {
        guard owns(token) else { return nil }
        pending = nil
        nextPage += 1
        self.hasMore = hasMore
        return ids.filter { seen.insert($0).inserted }
    }
}

private final class BrowseCatalogPageFooter: UICollectionReusableView {
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let retry = UIButton(type: .system)
    var onRetry: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        status.textColor = .themeSecondaryText
        spinner.color = .themeSecondary
        retry.tintColor = .themePrimary
        status.textAlignment = .center
        status.font = .preferredFont(forTextStyle: .subheadline)
        status.adjustsFontForContentSizeCategory = true
        spinner.hidesWhenStopped = true
        retry.setTitle(NSLocalizedString("Retry", comment: ""), for: .normal)
        retry.addTarget(self, action: #selector(retryTapped), for: .primaryActionTriggered)
        let stack = UIStackView(arrangedSubviews: [spinner, status, retry])
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(loading: Bool, error: Bool, hasMore: Bool) {
        retry.isHidden = !error
        if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
        status.text = error ? NSLocalizedString("Unable to load more", comment: "") :
            loading ? NSLocalizedString("Loading more apps…", comment: "") :
            hasMore ? NSLocalizedString("Scroll to load more", comment: "") :
            NSLocalizedString("All apps loaded", comment: "")
    }

    @objc private func retryTapped() { onRetry?() }
}

// MARK: - Bounded predictive artwork warmup
enum ArtworkLookahead {
    static func rows(count: Int, visible: [Int], forward: Bool) -> [Int] {
        guard count > 0 else { return [] }
        let shown = Set(visible.filter { $0 >= 0 && $0 < count })
        guard let first = shown.min(), let last = shown.max() else {
            return Array(0..<min(12, count))
        }
        var indices = [Int]()
        // Construct only the bounded neighborhood, never the full catalog.
        func addForward(_ limit: Int) {
            let start = last + 1
            let end = start + min(limit, count - start)
            if start < end { indices.append(contentsOf: start..<end) }
        }
        func addBackward(_ limit: Int) {
            let start = max(0, first - limit)
            if start < first { indices.append(contentsOf: (start..<first).reversed()) }
        }
        if forward { addForward(10); addBackward(2) }
        else { addBackward(10); addForward(2) }
        return indices
    }
}

struct ArtworkWarmupCandidate: Hashable, Sendable {
    enum Destination: Hashable, Sendable { case memory, screenshotMemory, disk }
    let url: URL
    let destination: Destination
}

// Only outstanding tasks and the latest window are retained. Retiring a task
// early doesn't free a slot until its actual completion/cancellation callback.
struct ArtworkWarmupWindow {
    struct Flight {
        let token: UUID
        let candidate: ArtworkWarmupCandidate
    }
    private(set) var desired: [ArtworkWarmupCandidate] = []
    private(set) var active: [UUID: ArtworkWarmupCandidate] = [:]
    private var attempted = Set<ArtworkWarmupCandidate>()
    private var cancelling = Set<UUID>()

    mutating func replace(_ candidates: [ArtworkWarmupCandidate]) -> [UUID] {
        var urls = Set<URL>()
        var ordered = [ArtworkWarmupCandidate]()
        for candidate in candidates {
            if urls.insert(candidate.url).inserted { ordered.append(candidate) }
            if ordered.count == 24 { break }
        }
        desired = ordered
        let wanted = Set(desired)
        attempted.formIntersection(wanted)
        var obsolete = [UUID]()
        for (token, item) in active where !wanted.contains(item) {
            if cancelling.insert(token).inserted { obsolete.append(token) }
        }
        return obsolete
    }

    mutating func cancelVisible(_ url: URL) -> [UUID] {
        let remaining = desired.filter { $0.url != url }
        return replace(remaining)
    }

    mutating func begin() -> Flight? {
        guard active.count < 2,
              let candidate = desired.first(where: { proposed in
                  !attempted.contains(proposed) && !active.values.contains(where: { $0.url == proposed.url })
              }) else { return nil }
        let token = UUID()
        active[token] = candidate
        attempted.insert(candidate)
        return Flight(token: token, candidate: candidate)
    }

    // All outcomes (success, failure, cancellation) release the exact slot.
    // Errors aren't retried repeatedly while the user's viewport is unchanged.
    @discardableResult mutating func finish(_ token: UUID) -> Bool {
        cancelling.remove(token)
        return active.removeValue(forKey: token) != nil
    }
}

@MainActor
final class BrowseArtworkWarmer {
    static let shared = BrowseArtworkWarmer()

    private let monitor = NWPathMonitor()
    private var networkAllowed = false
    private var foreground = false
    private var observations = Set<AnyCancellable>()
    private var owner: UUID?
    private var apps: [NSManagedObjectID] = []
    private var sources: [NSManagedObjectID] = []
    private var recentlyVisible: [URL] = []
    private var resolver: Task<Void, Never>?
    private var revision = UUID()
    private var window = ArtworkWarmupWindow()
    private var tasks = [UUID: Task<Void, Never>]()

    private init() {
        foreground = UIApplication.shared.applicationState == .active
        monitor.pathUpdateHandler = { [weak self] path in
            let allowed = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                && !path.usesInterfaceType(.cellular)
            Task { @MainActor [weak self] in self?.setNetworkAllowed(allowed) }
        }
        monitor.start(queue: DispatchQueue(label: "io.sidestore.browse-artwork-network"))
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.setForeground(true) }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.setForeground(false) }
            .store(in: &observations)
    }

    func activate(_ id: UUID) {
        guard owner != id else { return }
        reset()
        owner = id
    }

    func deactivate(_ id: UUID) {
        guard owner == id else { return }
        reset()
        owner = nil
    }

    func clear(_ id: UUID) {
        guard owner == id else { return }
        reset()
    }

    func update(_ id: UUID, apps incomingApps: [NSManagedObjectID], sources incomingSources: [NSManagedObjectID]) {
        guard owner == id else { return }
        let nextApps = Array(incomingApps.prefix(12))
        let nextSources = Array(incomingSources.prefix(4))
        guard nextApps != apps || nextSources != sources else { return }
        apps = nextApps
        sources = nextSources
        resolve()
    }

    func prioritizeVisible(_ url: URL, owner id: UUID? = nil) {
        guard owner != nil, id == nil || owner == id else { return }
        recentlyVisible.removeAll { $0 == url }
        recentlyVisible.append(url)
        if recentlyVisible.count > 32 { recentlyVisible.removeFirst() }
        cancel(window.cancelVisible(url))
        pump()
    }

    private var canWarm: Bool { owner != nil && networkAllowed && foreground }

    private func setNetworkAllowed(_ allowed: Bool) {
        guard networkAllowed != allowed else { return }
        networkAllowed = allowed
        resolve()
    }

    private func setForeground(_ active: Bool) {
        guard foreground != active else { return }
        foreground = active
        resolve()
    }

    private func reset() {
        apps.removeAll()
        sources.removeAll()
        recentlyVisible.removeAll()
        stopResolution()
        cancel(window.replace([]))
    }

    private func stopResolution() {
        resolver?.cancel()
        resolver = nil
        revision = UUID()
    }

    private func resolve() {
        stopResolution()
        guard canWarm, !apps.isEmpty || !sources.isEmpty else {
                cancel(window.replace([]))
            return
        }
        let token = revision
        let appIDs = apps
        let sourceIDs = sources
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        // Debounce the small metadata lookup on fast scrolling. The previous
        // window may already contain useful overlap; obsolete work is replaced
        // as soon as this bounded lookup finishes.
        resolver = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 90_000_000)
                try Task.checkCancellation()
                let reader = DatabaseManager.shared.persistentContainer.newBackgroundContext()
                let requests = await reader.perform {
                    var nearest = [ArtworkWarmupCandidate]()
                    var icons = [ArtworkWarmupCandidate]()
                    var screenshots = [ArtworkWarmupCandidate]()
                    for (offset, id) in appIDs.enumerated() {
                        guard let app = (try? reader.existingObject(with: id)) as? StoreApp,
                              !app.isDeleted, app.managedObjectContext != nil else { continue }
                        let icon = ArtworkWarmupCandidate(url: app.iconURL, destination: .memory)
                        if offset < 4 { nearest.append(icon) } else { icons.append(icon) }
                        // Bound relationship inspection too. Only the first
                        // usable screenshot per upcoming app is considered.
                        var fallback: AppScreenshot?
                        var preferred: AppScreenshot?
                        for index in 0..<min(8, app._screenshots.count) {
                            guard let shot = app._screenshots.object(at: index) as? AppScreenshot else { continue }
                            if fallback == nil { fallback = shot }
                            if shot.deviceType == (tablet ? .ipad : .iphone) { preferred = shot; break }
                        }
                        if let shot = preferred ?? fallback {
                            // Match the shipping card's resize cache key for the
                            // closest four. More distant previews only need bytes.
                            if offset < 4 {
                                nearest.append(.init(url: shot.imageURL, destination: .screenshotMemory))
                            } else {
                                screenshots.append(.init(url: shot.imageURL, destination: .disk))
                            }
                        }
                    }
                    for id in sourceIDs {
                        guard let source = (try? reader.existingObject(with: id)) as? Source,
                              !source.isDeleted, source.managedObjectContext != nil,
                              let url = source.effectiveIconURL else { continue }
                        icons.append(.init(url: url, destination: .memory))
                    }
                    return nearest + icons + screenshots
                }
                try Task.checkCancellation()
                guard let self, self.revision == token, self.canWarm else { return }
                self.resolver = nil
                let fresh = requests.filter { request in
                    guard !self.recentlyVisible.contains(request.url),
                          let scheme = request.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
                    return true
                }
                self.cancel(self.window.replace(fresh))
                self.pump()
            } catch { /* The visible loader remains independent of this optional work. */ }
        }
    }

    private func cancel(_ tokens: [UUID]) {
        for token in tokens { tasks[token]?.cancel() }
    }

    private func pump() {
        guard canWarm, resolver == nil else { return }
        while let flight = window.begin() {
            let token = flight.token
            let candidate = flight.candidate
            tasks[token] = Task { @MainActor [weak self] in
                defer {
                    if let self {
                        self.tasks.removeValue(forKey: token)
                        self.window.finish(token)
                        self.pump()
                    }
                }
                guard !Task.isCancelled else { return }
                // No speculative cellular/metered/Low Data Mode transfers.
                // The URLRequest policy also protects a path change in-flight.
                var urlRequest = URLRequest(url: candidate.url)
                urlRequest.allowsCellularAccess = false
                urlRequest.allowsExpensiveNetworkAccess = false
                urlRequest.allowsConstrainedNetworkAccess = false
                let pipeline = ImagePipeline.shared
                let request: ImageRequest
                if candidate.destination == .screenshotMemory {
                    request = ImageRequest(urlRequest: urlRequest,
                                           processors: [ImageProcessors.Resize(size: CGSize(width: 250, height: 500))],
                                           priority: .low)
                } else {
                    request = ImageRequest(urlRequest: urlRequest, priority: .low)
                }
                // The existing Nuke DataCache (512MB) is shared across launches.
                // A data-only request stores original bytes without image decode.
                if candidate.destination == .disk {
                    guard pipeline.configuration.dataCache != nil else { return }
                    _ = try? await pipeline.data(for: request)
                } else {
                    _ = try? await pipeline.image(for: request)
                }
            }
        }
    }
}
// MARK: - End bounded predictive artwork warmup

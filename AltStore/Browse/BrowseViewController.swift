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
    private var previousPageButton: UIBarButtonItem?
    private var nextPageButton: UIBarButtonItem?
    private let pageSize = 48
    private var pageCursor = BrowseCatalogPageCursor()
    private var pageIndex: Int { pageCursor.index }
    private var hasNextPage: Bool { pageCursor.hasNext }
    private var catalogLoading = false
    private var catalogError: Error?
    private var catalogTask: Task<Void, Never>?
    private var catalogGeneration = UUID()
    private var inlineSearchText: String?
    private var inlineSearchPredicate: NSPredicate?
    private lazy var catalogContext = DatabaseManager.shared.persistentContainer.newBackgroundContext()
    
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
        
        self.collectionView.backgroundColor = .altBackground
        self.collectionView.alwaysBounceVertical = true
        
        #if !os(tvOS)
        let searchController = UISearchController(searchResultsController: nil)
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchResultsUpdater = self
        self.navigationItem.searchController = searchController
        #endif

        self.collectionView.register(AppCardCollectionViewCell.self, forCellWithReuseIdentifier: CellContentGenericCellIdentifier)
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
        // Refresh after returning from an app detail or source-management screen.
        // Retry even when the very first local read failed. No network refresh is needed.
        if !catalogLoading { self.loadCatalogPage(reset: false) }
        else { self.update() }
    }
    
    override func viewDidDisappear(_ animated: Bool) 
    {
        super.viewDidDisappear(animated)
        
        self.navigationController?.navigationBar.tintColor = nil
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
                if case .some(.success) = result { self.loadCatalogPage(reset: false) }
                else { self.update() }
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
    
    func makeDataSource() -> ArrayCollectionViewDataSource<StoreApp>
    {
        let dataSource = ArrayCollectionViewDataSource<StoreApp>(items: [])
        dataSource.proxy = self
        dataSource.placeholderView = self.placeholderView
        dataSource.cellConfigurationHandler = { [weak self] (cell, app, indexPath) in
            guard let self, let cell = cell as? AppCardCollectionViewCell else { return }
            cell.usesBrowseSelfSizing = true
            cell.applyHorizontalMargins(from: self.view)
            cell.configure(for: app, showSourceIcon: self.source == nil)
            cell.bannerView.iconImageView.image = nil
            cell.bannerView.iconImageView.isIndicatingActivity = true
            cell.bannerView.button.addTarget(self, action: #selector(BrowseViewController.performAppAction(_:)), for: .primaryActionTriggered)
            cell.bannerView.button.activityIndicatorView.style = .medium
            cell.bannerView.button.activityIndicatorView.color = .white
            cell.tintColor = app.tintColor ?? .altPrimary
            cell.browseIconTask?.cancel()
            let objectID = app.objectID
            let iconURL = app.iconURL
            cell.browseIconTask = Task { @MainActor [weak self, weak cell] in
                let image = try? await ImagePipeline.shared.image(for: iconURL)
                guard !Task.isCancelled, let self, let cell,
                      let current = self.collectionView.indexPath(for: cell),
                      self.dataSource.isValidIndexPath(current),
                      self.dataSource.item(at: current).objectID == objectID else { return }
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

    func loadCatalogPage(reset: Bool, debounce: Bool = false, scrollToTop: Bool = false, targetPage: Int? = nil)
    {
        guard isViewLoaded else { return }
        catalogTask?.cancel()
        // The cursor describes the rows on screen, not an uncommitted request.
        if reset { pageCursor = BrowseCatalogPageCursor() }
        let requested = targetPage ?? pageIndex
        let generation = UUID()
        catalogGeneration = generation
        catalogLoading = true
        catalogError = nil
        if reset { self.dataSource.items = [] }
        updatePageControls()
        update()

        let request = makeFetchRequest(page: requested)
        let context = catalogContext
        let pageSize = self.pageSize
        let began = CFAbsoluteTimeGetCurrent()
        catalogTask = Task { [weak self] in
            do {
                if debounce { try await Task.sleep(nanoseconds: 250_000_000) }
                try Task.checkCancellation()
                let ids = try await context.perform {
                    // Fetch at most one page plus a sentinel from the persistent store.
                    try context.fetch(request)
                }
                try Task.checkCancellation()
                guard let self, self.catalogGeneration == generation else { return }
                self.catalogLoading = false
                let viewContext = DatabaseManager.shared.viewContext
                let apps: [StoreApp] = ids.prefix(pageSize).compactMap { id in
                    guard let object = try? viewContext.existingObject(with: id),
                          let app = object as? StoreApp, !app.isDeleted, app.managedObjectContext != nil else { return nil }
                    return app
                }
                if !self.pageCursor.commit(requested: requested, rowCount: apps.count, hasNext: ids.count > pageSize) {
                    // The final page disappeared, including a deletion between the two reads.
                    self.loadCatalogPage(reset: true, scrollToTop: true)
                    return
                }
                self.dataSource.items = apps
                self.updatePageControls()
                self.update()
                if reset || scrollToTop {
                    self.collectionView.setContentOffset(
                        CGPoint(x: self.collectionView.contentOffset.x, y: -self.collectionView.adjustedContentInset.top),
                        animated: false)
                }
                debugLog("Browse page fetched: \(apps.count) apps in \(CFAbsoluteTimeGetCurrent() - began) seconds")
            } catch is CancellationError {
                // A newer query owns the UI. No stale results.
            } catch {
                guard let self, self.catalogGeneration == generation else { return }
                self.catalogLoading = false
                self.catalogError = error
                self.updatePageControls()
                self.update()
                if !self.dataSource.items.isEmpty { ToastView(error: error).show(in: self) }
                debugLog("Browse page fetch failed: \(error.localizedDescription)")
            }
        }
    }

    func updatePageControls()
    {
        previousPageButton?.isEnabled = !catalogLoading && pageIndex > 0
        nextPageButton?.isEnabled = !catalogLoading && hasNextPage
        if isViewLoaded {
            for case let footer as BrowseCatalogPageFooter in collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
                configureFooter(footer)
            }
        }
        #if !os(tvOS)
        navigationItem.prompt = catalogLoading ? NSLocalizedString("Loading…", comment: "") : "Page \(pageIndex + 1)"
        #endif
    }

    func configureFooter(_ footer: BrowseCatalogPageFooter) {
        footer.pageLabel.text = "Page \(pageIndex + 1)"
        footer.previousButton.isEnabled = !catalogLoading && pageIndex > 0
        footer.nextButton.isEnabled = !catalogLoading && hasNextPage
        footer.onPrevious = { [weak self] in self?.previousCatalogPage() }
        footer.onNext = { [weak self] in self?.nextCatalogPage() }
    }

    @objc func previousCatalogPage()
    {
        guard !catalogLoading, pageIndex > 0 else { return }
        loadCatalogPage(reset: false, scrollToTop: true, targetPage: pageIndex - 1)
    }

    @objc func nextCatalogPage()
    {
        guard !catalogLoading, hasNextPage else { return }
        loadCatalogPage(reset: false, scrollToTop: true, targetPage: pageIndex + 1)
    }

    func updateSources()
    {
        AppManager.shared.updateAllSources { result in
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
            self.title = NSLocalizedString("Source unavailable", comment: "")
            self.titleSourceIconView.isHidden = true
            self.titleCategoryIconView.isHidden = true
        }
        else if let source = self.source
        {
            tintColor = source.effectiveTintColor?.adjustedForDisplay ?? .altPrimary
            
            self.title = source.name
                        
            self.titleSourceIconView.backgroundColor = tintColor
            self.titleSourceIconView.isHidden = false
            
            self.titleCategoryIconView.isHidden = true
            
            if let iconURL = source.effectiveIconURL
            {
                Task { [weak self] in
                    do
                    {
                        let image = try await ImagePipeline.shared.image(for: iconURL)
                        guard let self else { return }
                        self.titleSourceIconView.image = image
                        self.titleSourceIconView.backgroundColor = .white
                    }
                    catch
                    {
                        debugLog("Failed to fetch source icon at \(iconURL). \(error.localizedDescription)")
                    }
                }
            }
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
        
        self.view.tintColor = tintColor
        
        #if !os(tvOS)
        let appearance = NavigationBarAppearance()
        appearance.configureWithTintColor(tintColor)
        appearance.configureWithDefaultBackground()
        
        let edgeAppearance = appearance.copy()
        edgeAppearance.configureWithTransparentBackground()
        
        self.navigationItem.standardAppearance = appearance
        self.navigationItem.scrollEdgeAppearance = edgeAppearance
        #endif
        
        // Necessary to tint UISearchController's inline bar button.
        self.navigationController?.navigationBar.tintColor = tintColor
        
        if let sortButton
        {
            sortButton.image = sortButton.image?.withTintColor(tintColor, renderingMode: .alwaysOriginal)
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
        
        let previous = UIBarButtonItem(image: UIImage(systemName: "chevron.left"), style: .plain, target: self, action: #selector(previousCatalogPage))
        let next = UIBarButtonItem(image: UIImage(systemName: "chevron.right"), style: .plain, target: self, action: #selector(nextCatalogPage))
        previous.accessibilityLabel = "Previous catalog page"
        next.accessibilityLabel = "Next catalog page"
        self.previousPageButton = previous
        self.nextPageButton = next
        self.navigationItem.rightBarButtonItems = [sortButton, next, previous]
        self.updatePageControls()
    }
}

private extension BrowseViewController
{
    func availableApp(at path: IndexPath) -> StoreApp? {
        guard dataSource.isValidIndexPath(path) else { return nil }
        let app = dataSource.item(at: path)
        return !app.isDeleted && app.managedObjectContext != nil ? app : nil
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
                        if let index = self.dataSource.items.firstIndex(where: { $0.objectID == requestedID })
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
        guard !dataSource.items.isEmpty, pageIndex > 0 || hasNextPage else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: 70)
    }

    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "BrowseCatalogPageFooter", for: indexPath) as! BrowseCatalogPageFooter
        configureFooter(footer)
        return footer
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

// Only commit after the ID fetch AND main-context resolution succeed. A cancelled or
// failed request must leave the rows, footer, page number and retry direction intact.
private struct BrowseCatalogPageCursor {
    private(set) var index = 0
    private(set) var hasNext = false

    mutating func commit(requested: Int, rowCount: Int, hasNext: Bool) -> Bool {
        guard requested == 0 || rowCount > 0 else { return false }
        self.index = requested
        self.hasNext = hasNext
        return true
    }
}

private final class BrowseCatalogPageFooter: UICollectionReusableView {
    let previousButton = UIButton(type: .system)
    let nextButton = UIButton(type: .system)
    let pageLabel = UILabel()
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        previousButton.setTitle(NSLocalizedString("Previous", comment: ""), for: .normal)
        nextButton.setTitle(NSLocalizedString("Next", comment: ""), for: .normal)
        previousButton.addTarget(self, action: #selector(goPrevious), for: .primaryActionTriggered)
        nextButton.addTarget(self, action: #selector(goNext), for: .primaryActionTriggered)
        pageLabel.textAlignment = .center
        pageLabel.font = .preferredFont(forTextStyle: .subheadline)
        pageLabel.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [previousButton, pageLabel, nextButton])
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func goPrevious() { onPrevious?() }
    @objc private func goNext() { onNext?() }
}

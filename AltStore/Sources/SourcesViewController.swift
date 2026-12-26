//
//  SourcesViewController.swift
//  AltStore
//
//  Created by Riley Testut on 3/17/20.
//  Copyright © 2020 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import CoreData
import Nuke

@objc(SourcesFooterView)
private final class SourcesFooterView: TextCollectionReusableView
{
    @IBOutlet var activityIndicatorView: UIActivityIndicatorView!
    @IBOutlet var textView: UITextView!
}

private extension UIAction.Identifier
{
    static let showDetails = UIAction.Identifier("io.sidestore.showDetails")
    static let showError = UIAction.Identifier("io.sidestore.showError")
}

private struct SourceListSummary: Sendable
{
    let visibleCount: Int?
    let updatedDate: Date?
}

final class SourcesViewController: UICollectionViewController
{
    var deepLinkSourceURL: URL? {
        didSet {
            self.handleAddSourceDeepLink()
        }
    }
    
    // The FRC remains the authoritative membership/default-order observer.
    // UIKit's diffable snapshot owns display order independently of FRC indices.
    private lazy var fetchedResultsController = self.makeFetchedResultsController()
    private lazy var dataSource = self.makeDataSource()
    private var sourcesByID: [NSManagedObjectID: Source] = [:]
    private var sortOption = SourceSortOption.current
    private var sortButton: UIBarButtonItem?
    private var snapshotInFlight = false
    private var snapshotPending = false
    private var pendingReconfigureIDs: Set<NSManagedObjectID> = []
    private var frcReconfigureIDs: Set<NSManagedObjectID> = []

    private let visibleIconRequests = CellPrefetchRequests<ObjectIdentifier>()
    private let iconWarmups = CellPrefetchRequests<NSManagedObjectID>()
    private var prefetchedSourceIDs: [IndexPath: NSManagedObjectID] = [:]
    private var representedSourceIDs: [ObjectIdentifier: NSManagedObjectID] = [:]

    // One background catalog scan precomputes local sort fields. Never walk app
    // or version relationships from a sort comparison on the UI thread.
    private let catalogSummaryQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private var summaryCache: [NSManagedObjectID: SourceListSummary] = [:]
    private var catalogSummaryJob: BlockOperation?
    private var catalogSummaryDebounce: DispatchWorkItem?
    private var catalogSummaryGeneration = 0
    private var catalogSummaryNeedsRefresh = false

    // Only one row summary may fault catalog data at a time; reused cells cancel stale work.
    private let summaryQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private var summaryJobs: [ObjectIdentifier: BlockOperation] = [:]

    private weak var _installingApp: StoreApp?
    
    private var placeholderView: PlaceholderView!
    private var placeholderViewButton: UIButton!
    private var placeholderViewCenterYConstraint: NSLayoutConstraint!
    
    private var appliedHorizontalMargins = [CGFloat]()
    private var pendingPositionSnapshot: ViewPositionSnapshot?
    private var lastSnapshotLeftInset: CGFloat = 0
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        
        // Ensure large titles
        #if !os(tvOS)
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .automatic
        #endif

        // Set title
        navigationItem.title = "Sources"
        navigationController?.navigationBar.layoutMargins.left = 20
        
        let layout = self.makeLayout()
        self.collectionView.collectionViewLayout = layout
        
        self.navigationController?.view.tintColor = .themePrimary
        
        self.collectionView.register(AppBannerCollectionViewCell.self, forCellWithReuseIdentifier: CellContentGenericCellIdentifier)
        
        // Creating the native diffable data source installs it as the collection's data source.
        _ = self.dataSource
        self.collectionView.prefetchDataSource = self
        self.collectionView.allowsSelectionDuringEditing = false
        do
        {
            try self.fetchedResultsController.performFetch()
        }
        catch
        {
            debugLog("[Sources] Unable to fetch source list: \(error.localizedDescription)")
        }
        self.installSortMenu()
        
        let backgroundView = UIView(frame: .zero)
        backgroundView.backgroundColor = .themeBackground
        self.collectionView.backgroundView = backgroundView
        
        self.placeholderView = PlaceholderView(frame: .zero)
        self.placeholderView.translatesAutoresizingMaskIntoConstraints = false
        self.placeholderView.textLabel.text = NSLocalizedString("Add More Sources!", comment: "")
        self.placeholderView.detailTextLabel.text = NSLocalizedString("Sources determine what apps are available in SideStore. The more sources you add, the better your SideStore experience will be.\n\nDon’t know where to start? Try adding one of our Recommended Sources!", comment: "")
        self.placeholderView.detailTextLabel.textAlignment = .natural
        backgroundView.addSubview(self.placeholderView)
        
        let fontDescriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .title3).bolded()
        self.placeholderView.textLabel.font = UIFont(descriptor: fontDescriptor, size: 0.0)
        self.placeholderView.detailTextLabel.font = UIFont.preferredFont(forTextStyle: .body)
        self.placeholderView.detailTextLabel.textAlignment = .natural
        
        self.placeholderViewButton = UIButton(type: .system, primaryAction: UIAction(title: NSLocalizedString("View Recommended Sources", comment: "")) { [weak self] _ in
            self?.performSegue(withIdentifier: "addSource", sender: nil)
        })
        self.placeholderView.textLabel.textColor = .themeText
        self.placeholderView.detailTextLabel.textColor = .themeSecondaryText
        self.placeholderViewButton.tintColor = .themePrimary
        self.placeholderViewButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        self.placeholderView.stackView.spacing = 15
        self.placeholderView.stackView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 15, leading: 15, bottom: 15, trailing: 15)
        self.placeholderView.stackView.isLayoutMarginsRelativeArrangement = true
        self.placeholderView.stackView.addArrangedSubview(self.placeholderViewButton)
        
        self.placeholderViewCenterYConstraint = self.placeholderView.safeAreaLayoutGuide.centerYAnchor.constraint(equalTo: backgroundView.centerYAnchor, constant: 0)
        
        NSLayoutConstraint.activate([
            self.placeholderViewCenterYConstraint,
            self.placeholderView.centerXAnchor.constraint(equalTo: backgroundView.centerXAnchor),
            self.placeholderView.leadingAnchor.constraint(equalTo: backgroundView.leadingAnchor),
            self.placeholderView.trailingAnchor.constraint(equalTo: backgroundView.trailingAnchor),
            
            self.placeholderView.topAnchor.constraint(equalTo: self.placeholderView.stackView.topAnchor),
            self.placeholderView.bottomAnchor.constraint(equalTo: self.placeholderView.stackView.bottomAnchor),
        ])

        // self.navigationItem.rightBarButtonItem = self.editButtonItem
        
        NotificationCenter.default.addObserver(self, selector: #selector(SourcesViewController.showInstallingAppToastView(_:)), name: AppManager.willInstallAppFromNewSourceNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sourceAddedDatesChanged(_:)), name: SourceAddedDates.changedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(catalogObjectsChanged(_:)), name: .NSManagedObjectContextObjectsDidChange, object: DatabaseManager.shared.viewContext)
        NotificationCenter.default.addObserver(self, selector: #selector(sourceCatalogDidFetch(_:)), name: AppManager.didFetchSourceNotification, object: nil)

        self.applySourceSnapshot()
        self.scheduleCatalogSummaryRefresh(immediate: true)
        self.update()
    }
    
    deinit
    {
        self.catalogSummaryDebounce?.cancel()
        self.catalogSummaryJob?.cancel()
        self.summaryQueue.cancelAllOperations()
        self.catalogSummaryQueue.cancelAllOperations()
    }

    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        
        self.handleAddSourceDeepLink()
    }
    
    override func viewSafeAreaInsetsDidChange()
    {
        super.viewSafeAreaInsetsDidChange()
        
        debugLog("[SidebarAnimation] Sources: safe area changed, left inset \(self.view.safeAreaInsets.left)")
        guard self.viewIfLoaded?.window != nil, !self.appliedHorizontalMargins.isEmpty else { return }
        let left = self.view.safeAreaInsets.left
        guard abs(left - self.lastSnapshotLeftInset) > 0.5 else { return }
        self.lastSnapshotLeftInset = left
        self.pendingPositionSnapshot = ViewPositionSnapshot(roots: self.collectionView.visibleLayoutRoots)
    }
    
    override func viewDidLayoutSubviews() 
    {
        super.viewDidLayoutSubviews()
        
        // Cells copy the margins when configured, so they kept the sidebar's inset after it was hidden.
        // Reapply when the margins change; this runs inside the sidebar's animation, so the rows slide with it.
        let margins = [self.view.layoutMargins.left, self.view.layoutMargins.right]
        if margins != self.appliedHorizontalMargins
        {
            let isInitialPass = self.appliedHorizontalMargins.isEmpty
            self.appliedHorizontalMargins = margins
            
            if !isInitialPass
            {
                let snapshot = self.pendingPositionSnapshot ?? ViewPositionSnapshot(roots: self.collectionView.visibleLayoutRoots)
                self.pendingPositionSnapshot = nil
                
                UIView.performWithoutAnimation {
                    for cell in self.collectionView.visibleCells
                    {
                        cell.applyHorizontalMargins(from: self.view)
                    }
                    
                    self.collectionView.collectionViewLayout.invalidateLayout()
                    self.collectionView.layoutIfNeeded()
                }
                snapshot.animateToCurrent(label: "Sources")
            }
        }
        
        // Vertically center placeholder view in gap below first item.
        
        let indexPath = IndexPath(item: 0, section: 0)
        guard let layoutAttributes = self.collectionView.layoutAttributesForItem(at: indexPath) else { return }
        
        let maxY = layoutAttributes.frame.maxY
        
        let constant = maxY / 2
        guard self.placeholderViewCenterYConstraint != nil else { return }
        if self.placeholderViewCenterYConstraint.constant != constant
        {
            self.placeholderViewCenterYConstraint.constant = constant
        }
    }
}

private extension SourcesViewController
{
    func makeLayout() -> UICollectionViewCompositionalLayout
    {
        var configuration = UICollectionLayoutListConfiguration(appearance: .grouped)
        #if !os(tvOS)
        configuration.showsSeparators = false
        #endif
        configuration.backgroundColor = .clear
        
        #if !os(tvOS)
        configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self else { return UISwipeActionsConfiguration(actions: []) }
            
            guard let source = self.source(at: indexPath) else { return UISwipeActionsConfiguration(actions: []) }
            var actions: [UIContextualAction] = []
            
            if source.identifier != Source.altStoreIdentifier
            {
                // Prevent users from removing AltStore source. Capture the
                // original identity rather than an index path or stale object.
                let sourceID = source.objectID
                let removeAction = UIContextualAction(style: .destructive,
                                                      title: NSLocalizedString("Remove", comment: "")) { [weak self] _, _, completion in
                    // Close the swipe right away, even if a simultaneous
                    // source update has already removed this row.
                    completion(false)
                    self?.removeSource(with: sourceID)
                }
                removeAction.image = UIImage(systemName: "trash.fill")
                
                actions.append(removeAction)
            }
            
            if let error = source.error
            {
                let viewErrorAction = UIContextualAction(style: .normal,
                                                         title: NSLocalizedString("View Error", comment: "")) { _, _, completion in
                    self.present(error)
                    completion(true)
                }
                viewErrorAction.backgroundColor = .systemYellow
                viewErrorAction.image = UIImage(systemName: "exclamationmark.circle.fill")
                
                actions.append(viewErrorAction)
            }
            
            let config = UISwipeActionsConfiguration(actions: actions)
            config.performsFirstActionWithFullSwipe = false
            
            return config
        }
        #endif
        
        let layout = UICollectionViewCompositionalLayout.list(using: configuration)
        return layout
    }
    
    func makeFetchedResultsController() -> NSFetchedResultsController<Source>
    {
        let fetchRequest = Source.fetchRequest()
        fetchRequest.returnsObjectsAsFaults = false
        // Preserve the exact existing Default order and one-section grouping.
        fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \Source.name, ascending: true),
                                        NSSortDescriptor(keyPath: \Source.identifier, ascending: true)]
        let controller = NSFetchedResultsController(fetchRequest: fetchRequest,
                                                     managedObjectContext: DatabaseManager.shared.viewContext,
                                                     sectionNameKeyPath: nil, cacheName: nil)
        controller.delegate = self
        return controller
    }

    func makeDataSource() -> UICollectionViewDiffableDataSource<Int, NSManagedObjectID>
    {
        UICollectionViewDiffableDataSource<Int, NSManagedObjectID>(collectionView: self.collectionView) { [weak self] collectionView, indexPath, sourceID in
            guard let self else { return nil }
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CellContentGenericCellIdentifier, for: indexPath) as! AppBannerCollectionViewCell
            guard let source = self.liveSource(with: sourceID) else {
                self.clearSourceCell(cell)
                return cell
            }
            self.configureSourceCell(cell, for: source)
            return cell
        }
    }

    func liveSource(with id: NSManagedObjectID) -> Source?
    {
        guard let source = sourcesByID[id], !source.isDeleted, source.managedObjectContext != nil else { return nil }
        return source
    }

    func source(at indexPath: IndexPath) -> Source?
    {
        guard let id = self.dataSource.itemIdentifier(for: indexPath) else { return nil }
        return liveSource(with: id)
    }

    func installSortMenu()
    {
        let image = UIImage(systemName: "arrow.up.arrow.down")
        let button = UIBarButtonItem(title: NSLocalizedString("Sort by…", comment: "Sources sort menu"), image: image, primaryAction: nil, menu: nil)
        button.tintColor = .themePrimary
        button.accessibilityIdentifier = "SourcesSortMenu"
        button.accessibilityLabel = NSLocalizedString("Sort Sources", comment: "")
        self.sortButton = button
        self.updateSortMenu()
        // Keep the storyboard's existing +/deep-link spinner as the first left
        // item, and append Sort beside it without replacing its segue/action.
        let existing = self.navigationItem.leftBarButtonItems ?? (self.navigationItem.leftBarButtonItem.map { [$0] } ?? [])
        self.navigationItem.leftBarButtonItems = existing + [button]
    }

    func updateSortMenu()
    {
        let actions = SourceSortOption.allCases.map { option in
            UIAction(title: option.title, state: self.sortOption == option ? .on : .off) { [weak self] _ in
                guard let self, self.sortOption != option else { return }
                self.sortOption = option
                SourceSortOption.current = option
                self.updateSortMenu()
                self.applySourceSnapshot()
            }
        }
        self.sortButton?.menu = UIMenu(title: NSLocalizedString("Sort by…", comment: "Sources sort menu"),
                                      options: [.singleSelection], children: actions)
        self.sortButton?.accessibilityValue = self.sortOption.title
        switch self.sortOption {
        case .added:
            self.sortButton?.accessibilityHint = NSLocalizedString("Sources added before dates were recorded appear last.", comment: "")
        case .updated:
            self.sortButton?.accessibilityHint = NSLocalizedString("Uses the latest app release or news date in each source.", comment: "")
        default:
            self.sortButton?.accessibilityHint = nil
        }
    }

    var usesCatalogSortSummary: Bool
    {
        switch sortOption {
        case .updated, .mostApps, .fewestApps: return true
        default: return false
        }
    }

    func applySourceSnapshot(reconfiguring ids: Set<NSManagedObjectID> = [])
    {
        self.pendingReconfigureIDs.formUnion(ids)
        guard !self.snapshotInFlight else {
            self.snapshotPending = true
            return
        }
        self.snapshotPending = false
        let sources = (self.fetchedResultsController.fetchedObjects ?? []).filter { !$0.isDeleted && $0.managedObjectContext != nil }
        let added = SourceAddedDates.snapshot()
        let values = sources.enumerated().map { index, source in
            let summary = self.summaryCache[source.objectID]
            return SourceSortSnapshot(identifier: source.identifier, name: source.name, defaultIndex: index,
                                      addedDate: added[source.identifier], updatedDate: summary?.updatedDate,
                                      visibleCount: summary?.visibleCount)
        }
        let ordered = SourceSortSnapshot.sorted(values, by: self.sortOption).map { sources[$0.defaultIndex].objectID }
        let current = self.dataSource.snapshot()
        let previousIDs = Set(current.itemIdentifiers)
        let nextIDs = Set(ordered)
        // Keep any still-displayed old IDs available for the duration of a
        // diffable transition. Deleted rows are guarded when resolving an ID.
        for source in sources { self.sourcesByID[source.objectID] = source }
        self.summaryCache = self.summaryCache.filter { nextIDs.contains($0.key) }
        for id in previousIDs.subtracting(nextIDs) { self.iconWarmups.cancel(id) }
        self.prefetchedSourceIDs = self.prefetchedSourceIDs.filter { nextIDs.contains($0.value) }
        let updates = self.pendingReconfigureIDs.intersection(previousIDs).intersection(nextIDs)
        self.pendingReconfigureIDs.removeAll()
        
        guard current.sectionIdentifiers != [0] || current.itemIdentifiers != ordered || !updates.isEmpty else {
            self.sourcesByID = self.sourcesByID.filter { nextIDs.contains($0.key) }
            self.update()
            return
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, NSManagedObjectID>()
        snapshot.appendSections([0])
        snapshot.appendItems(ordered, toSection: 0)
        if !updates.isEmpty { snapshot.reconfigureItems(Array(updates)) }
        self.snapshotInFlight = true
        // On iOS 15+ a nonanimated apply still uses the identity diff, not a
        // reloadData, so a user sort does not invalidate existing artwork.
        self.dataSource.apply(snapshot, animatingDifferences: false) { [weak self] in
            guard let self else { return }
            self.snapshotInFlight = false
            self.sourcesByID = self.sourcesByID.filter { nextIDs.contains($0.key) }
            self.update()
            if self.snapshotPending || !self.pendingReconfigureIDs.isEmpty {
                self.applySourceSnapshot()
            }
        }
    }

    @objc func sourceAddedDatesChanged(_ notification: Notification)
    {
        if self.sortOption == .added { self.applySourceSnapshot() }
    }

    func configureSourceCell(_ cell: AppBannerCollectionViewCell, for source: Source)
    {
        let key = ObjectIdentifier(cell)
        self.visibleIconRequests.cancel(key)
        self.summaryJobs.removeValue(forKey: key)?.cancel()
        self.representedSourceIDs[key] = source.objectID

        cell.layoutMargins.top = 5
        cell.layoutMargins.bottom = 5
        cell.applyHorizontalMargins(from: self.view)
        
        cell.bannerView.configure(for: source)
        cell.bannerView.button.isHidden = false
        
        self.loadSourceIcon(for: source, in: cell)
        
        // Display the row immediately. Counts and dates come from a private context.
        
        UIView.performWithoutAnimation {
            cell.bannerView.button.style = .custom
            
            let contentWidth: CGFloat
            if let error = source.error
            {
                let image = UIImage(systemName: "exclamationmark")?.withTintColor(.black, renderingMode: .alwaysOriginal)
                cell.bannerView.button.setImage(image, for: .normal)
                cell.bannerView.button.setTitle(nil, for: .normal)
                cell.bannerView.button.tintColor = .systemYellow.withAlphaComponent(0.75)
                contentWidth = image?.size.width ?? 7.0
                
                let action = UIAction(identifier: .showError) { [weak self] _ in
                    self?.present(error)
                }
                cell.bannerView.button.addAction(action, for: .primaryActionTriggered)
                cell.bannerView.button.removeAction(identifiedBy: .showDetails, for: .primaryActionTriggered)
            }
            else
            {
                let text = "…"
                cell.bannerView.button.setImage(nil, for: .normal)
                cell.bannerView.button.setTitle(text, for: .normal)
                cell.bannerView.button.tintColor = .themeSecondary
                
                let font = UIFont.boldSystemFont(ofSize: 14)
                contentWidth = (text as NSString).size(withAttributes: [.font: font]).width
                
                let action = UIAction(identifier: .showDetails) { [weak self, weak source] _ in
                    guard let source, !source.isDeleted, source.managedObjectContext != nil else { return }
                    self?.showSourceDetails(for: source)
                }
                cell.bannerView.button.addAction(action, for: .primaryActionTriggered)
                cell.bannerView.button.removeAction(identifiedBy: .showError, for: .primaryActionTriggered)
            }
            
            var config = cell.bannerView.button.configuration ?? UIButton.Configuration.plain()
            config.cornerStyle = .capsule
            let horizontalPadding = max(0, (31.0 - contentWidth) / 2.0)
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: horizontalPadding, bottom: 0, trailing: horizontalPadding)
            cell.bannerView.button.configuration = config
        }
        
        cell.bannerView.subtitleLabel.text = String(format: NSLocalizedString("Last Updated: %@", comment: ""), "…")
        cell.bannerView.subtitleLabel.numberOfLines = 1
        cell.bannerView.accessibilityLabel = source.name
        self.loadSummary(for: source, in: cell)

        if source.identifier != Source.altStoreIdentifier
        {
            cell.accessories = [.delete(displayed: .whenEditing)]
        }
        else
        {
            cell.accessories = []
        }
        
        cell.bannerView.accessibilityTraits.remove(.button)
        
        // Make sure refresh button is correct size.
        cell.layoutIfNeeded()

    }

    func clearSourceCell(_ cell: AppBannerCollectionViewCell)
    {
        let key = ObjectIdentifier(cell)
        self.visibleIconRequests.cancel(key)
        self.summaryJobs.removeValue(forKey: key)?.cancel()
        self.representedSourceIDs.removeValue(forKey: key)
        cell.bannerView.titleLabel.text = NSLocalizedString("Source unavailable", comment: "")
        cell.bannerView.accessibilityLabel = cell.bannerView.titleLabel.text
        cell.bannerView.subtitleLabel.text = nil
        cell.bannerView.iconImageView.image = nil
        cell.bannerView.iconImageView.isIndicatingActivity = false
        cell.bannerView.button.isHidden = true
        cell.bannerView.button.removeAction(identifiedBy: .showDetails, for: .primaryActionTriggered)
        cell.bannerView.button.removeAction(identifiedBy: .showError, for: .primaryActionTriggered)
        cell.accessories = []
    }

    func loadSourceIcon(for source: Source, in cell: AppBannerCollectionViewCell)
    {
        let key = ObjectIdentifier(cell)
        let sourceID = source.objectID
        self.visibleIconRequests.cancel(key)
        cell.bannerView.iconImageView.image = nil
        guard let url = source.effectiveIconURL else {
            cell.bannerView.iconImageView.isIndicatingActivity = false
            return
        }
        if let cached = ImagePipeline.shared.cache[url] {
            cell.bannerView.iconImageView.image = cached.image
            cell.bannerView.iconImageView.isIndicatingActivity = false
            return
        }
        cell.bannerView.iconImageView.isIndicatingActivity = true
        self.visibleIconRequests.start(key) { [weak self, weak cell] token in
            let result = await visiblePrefetchResult { try await ImagePipeline.shared.image(for: url) }
            guard let self, let cell, !Task.isCancelled,
                  self.visibleIconRequests.owns(token, for: key),
                  self.representedSourceIDs[key] == sourceID else { return }
            cell.bannerView.iconImageView.isIndicatingActivity = false
            switch result {
            case .success(let image): cell.bannerView.iconImageView.image = image
            case .failure(let error): debugLog("Error loading image: \(error)")
            }
        }
    }

    nonisolated static func readSourceSummary(for sourceID: NSManagedObjectID,
                                               in context: NSManagedObjectContext,
                                               cancelled: @escaping () -> Bool) -> SourceListSummary?
    {
        guard !sourceID.isTemporaryID, !cancelled() else { return nil }
        return try? context.performAndWait {
            // Reset between source scans so a large catalog doesn't retain every
            // app/version/news fault in the sorting worker's context.
            defer { context.reset() }
            guard !cancelled(), let record = try context.existingObject(with: sourceID) as? Source else {
                throw CancellationError()
            }
            let request = StoreApp.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "%K == %@", #keyPath(StoreApp._source), record),
                StoreApp.visibleAppsPredicate
            ])
            let count = try? context.count(for: request)
            let updated = record.mostRecentCatalogDate(unlessCancelled: cancelled)
            guard !cancelled() else { throw CancellationError() }
            return SourceListSummary(visibleCount: count, updatedDate: updated)
        }
    }

    func loadSummary(for source: Source, in cell: AppBannerCollectionViewCell)
    {
        let key = ObjectIdentifier(cell)
        self.summaryJobs.removeValue(forKey: key)?.cancel()
        let sourceID = source.objectID
        if let cached = self.summaryCache[sourceID] {
            self.renderSummary(cached, for: source, in: cell)
            return
        }

        let job = BlockOperation()
        self.summaryJobs[key] = job
        let generation = self.catalogSummaryGeneration
        let container = DatabaseManager.shared.persistentContainer
        job.addExecutionBlock { [weak self, weak cell, weak job] in
            guard let job, !job.isCancelled else { return }
            let context = container.newBackgroundContext()
            let summary = Self.readSourceSummary(for: sourceID, in: context, cancelled: { job.isCancelled })
            guard !job.isCancelled else { return }
            DispatchQueue.main.async { [weak self, weak cell] in
                guard let self, self.summaryJobs[key] === job else { return }
                self.summaryJobs.removeValue(forKey: key)
                guard let cell, self.representedSourceIDs[key] == sourceID,
                      self.catalogSummaryGeneration == generation,
                      let current = self.liveSource(with: sourceID) else { return }
                if let summary { self.summaryCache[sourceID] = summary }
                self.renderSummary(summary, for: current, in: cell)
            }
        }
        self.summaryQueue.addOperation(job)
    }

    func renderSummary(_ summary: SourceListSummary?, for source: Source, in cell: AppBannerCollectionViewCell)
    {
        let hasError = source.error != nil
        guard let summary else {
            cell.bannerView.subtitleLabel.text = NSLocalizedString("Catalog details unavailable", comment: "")
            if !hasError { cell.bannerView.button.setTitle("—", for: .normal) }
            return
        }
        let date = summary.updatedDate.map { Date().relativeDateString(since: $0, dateFormatter: Date.shortDateFormatter) }
            ?? NSLocalizedString("Never", comment: "")
        let subtitle = String(format: NSLocalizedString("Last Updated: %@", comment: ""), date)
        cell.bannerView.subtitleLabel.text = subtitle
        if let count = summary.visibleCount {
            let noun = AttributedString(localized: "^[\(count) app](inflect: true)")
            cell.bannerView.accessibilityLabel = source.name + "\n" + subtitle + ".\n" + String(noun.characters)
        } else {
            cell.bannerView.accessibilityLabel = source.name + "\n" + subtitle
        }
        if !hasError {
            let text = summary.visibleCount.map(String.init) ?? "—"
            cell.bannerView.button.setTitle(text, for: .normal)
            let width = (text as NSString).size(withAttributes: [.font: UIFont.boldSystemFont(ofSize: 14)]).width
            let padding = max(0, (31.0 - width) / 2.0)
            var config = cell.bannerView.button.configuration ?? .plain()
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: padding, bottom: 0, trailing: padding)
            cell.bannerView.button.configuration = config
        }
    }

    @objc nonisolated func sourceCatalogDidFetch(_ notification: Notification)
    {
        // AppManager may post from its completed background fetch/save. This
        // only refreshes local summaries; it never starts a network refresh.
        DispatchQueue.main.async { [weak self] in
            self?.scheduleCatalogSummaryRefresh()
        }
    }

    @objc func catalogObjectsChanged(_ notification: Notification)
    {
        // App/news/version changes may not modify a Source's scalar fields,
        // but they can change its exact visible count or publisher update date.
        let keys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
                    NSRefreshedObjectsKey, NSInvalidatedObjectsKey]
        let relevant = keys.contains { key in
            (notification.userInfo?[key] as? Set<NSManagedObject>)?.contains {
                $0 is Source || $0 is StoreApp || $0 is AppVersion || $0 is NewsItem
            } ?? false
        }
        if relevant || notification.userInfo?[NSInvalidatedAllObjectsKey] != nil {
            self.scheduleCatalogSummaryRefresh()
        }
    }

    func scheduleCatalogSummaryRefresh(immediate: Bool = false)
    {
        // Source refresh can merge hundreds of changes. Let the one current
        // pass finish and coalesce a follow-up instead of restarting its full
        // scan on every notification and never producing a complete snapshot.
        if self.catalogSummaryJob != nil {
            self.catalogSummaryNeedsRefresh = true
            return
        }
        self.catalogSummaryGeneration += 1
        let generation = self.catalogSummaryGeneration
        self.catalogSummaryDebounce?.cancel()
        if immediate {
            self.beginCatalogSummaryScan(generation: generation)
        } else {
            let work = DispatchWorkItem { [weak self] in
                self?.beginCatalogSummaryScan(generation: generation)
            }
            self.catalogSummaryDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    func beginCatalogSummaryScan(generation: Int)
    {
        guard generation == self.catalogSummaryGeneration else { return }
        self.catalogSummaryDebounce = nil
        let ids = (self.fetchedResultsController.fetchedObjects ?? []).map(\.objectID).filter { !$0.isTemporaryID }
        let job = BlockOperation()
        self.catalogSummaryJob = job
        let container = DatabaseManager.shared.persistentContainer
        job.addExecutionBlock { [weak self, weak job] in
            guard let job, !job.isCancelled else { return }
            let context = container.newBackgroundContext()
            var summaries: [NSManagedObjectID: SourceListSummary] = [:]
            summaries.reserveCapacity(ids.count)
            // Compute once per source and generation, never inside the order
            // comparator. One private-context read lane stays bounded.
            for id in ids {
                guard !job.isCancelled else { return }
                if let summary = Self.readSourceSummary(for: id, in: context, cancelled: { job.isCancelled }) {
                    summaries[id] = summary
                }
            }
            guard !job.isCancelled else { return }
            let result = summaries
            DispatchQueue.main.async { [weak self] in
                guard let self, self.catalogSummaryJob === job,
                      self.catalogSummaryGeneration == generation, !job.isCancelled else { return }
                self.catalogSummaryJob = nil
                let currentIDs = Set((self.fetchedResultsController.fetchedObjects ?? []).map(\.objectID))
                self.summaryCache = self.summaryCache.filter { currentIDs.contains($0.key) }
                for id in ids where currentIDs.contains(id) {
                    self.summaryCache[id] = result[id]
                }
                // Repaint only the already-displayed identity. No data-source
                // reload, artwork restart or stale index path.
                for case let cell as AppBannerCollectionViewCell in self.collectionView.visibleCells {
                    let key = ObjectIdentifier(cell)
                    guard let id = self.representedSourceIDs[key], let source = self.liveSource(with: id) else { continue }
                    self.summaryJobs.removeValue(forKey: key)?.cancel()
                    self.renderSummary(self.summaryCache[id], for: source, in: cell)
                }
                if self.usesCatalogSortSummary { self.applySourceSnapshot() }
                if self.catalogSummaryNeedsRefresh {
                    self.catalogSummaryNeedsRefresh = false
                    self.scheduleCatalogSummaryRefresh()
                }
            }
        }
        self.catalogSummaryQueue.addOperation(job)
    }

    @IBSegueAction
    func makeSourceDetailViewController(_ coder: NSCoder, sender: Any?) -> UIViewController?
    {
        guard let source = sender as? Source else { return nil }
        
        let sourceDetailViewController = SourceDetailViewController(source: source, coder: coder)
        return sourceDetailViewController
    }
    
    @IBAction
    func unwindFromAddSource(_ segue: UIStoryboardSegue)
    {
    }
}

private extension SourcesViewController
{
    func handleAddSourceDeepLink()
    {
        Task {
            guard let url = self.deepLinkSourceURL, self.view.window != nil else { return }
            
            // Only handle deep link once.
            self.deepLinkSourceURL = nil
            
            self.navigationItem.leftBarButtonItem?.isIndicatingActivity = true
            
            func finish(_ result: Result<Void, Error>)
            {
                DispatchQueue.main.async {
                    switch result
                    {
                    case .success: break
                    case .failure(let error) where error is CancellationError: break
                        
                    case .failure(var error as SourceError):
                        let title = String(format: NSLocalizedString("“%@” could not be added to SideStore.", comment: ""), error.$source.name)
                        error.errorTitle = title
                        self.present(error)
                        
                    case .failure(let error as NSError):
                        self.present(error.withLocalizedTitle(NSLocalizedString("Unable to Add Source", comment: "")))
                    }
                    
                    self.navigationItem.leftBarButtonItem?.isIndicatingActivity = false
                }
            }
            
            // The operation decodes on its private child. Its returned preview must
            // belong to a main-queue context because SourceDetail reads it in UIKit.
            // This isolated context is deliberately never saved: preview is not Add.
            let previewContext = DatabaseManager.shared.persistentContainer.newViewContext(parent: nil)
            do {
                let source = try await AppManager.shared.fetchSource(sourceURL: url, managedObjectContext: previewContext)
                guard self.viewIfLoaded?.window != nil else { finish(.success(())); return }
                showSourceDetails(for: source)
                finish(.success(()))
            } catch {
                finish(.failure(error))
            }
        }
    }

    func present(_ error: Error)
    {
        if let transitionCoordinator = self.transitionCoordinator
        {
            transitionCoordinator.animate(alongsideTransition: nil) { _ in
                self.present(error)
            }
            
            return
        }
        
        let nsError = error as NSError
        let title = nsError.localizedTitle // OK if nil.
        let message = [nsError.localizedDescription, nsError.localizedDebugDescription, nsError.localizedRecoverySuggestion].compactMap { $0 }.joined(separator: "\n\n")
        
        let alertController = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alertController.addAction(.ok)
        self.present(alertController, animated: true, completion: nil)
    }
    
    func removeSource(with sourceID: NSManagedObjectID, completionHandler: ((Bool) -> Void)? = nil)
    {
        Task {
            // A swipe can remain open across a sort, merge, or concurrent
            // removal. Resolve the exact committed FRC member at execution,
            // never whichever source happens to occupy the old row index.
            guard let source = self.fetchedResultsController.fetchedObjects?.first(where: { $0.objectID == sourceID }),
                  !source.isDeleted, source.managedObjectContext != nil,
                  source.identifier != Source.altStoreIdentifier else {
                completionHandler?(false)
                return
            }
            do
            {
                try await AppManager.shared.remove(source, presentingViewController: self)
                
                completionHandler?(true)
            }
            catch is CancellationError
            {
                completionHandler?(false)
            }
            catch
            {
                completionHandler?(false)
                self.present(error)
            }
        }
    }
    
    func showSourceDetails(for source: Source)
    {
        self.performSegue(withIdentifier: "showSourceDetails", sender: source)
    }
    
    func update()
    {
        guard self.placeholderView != nil else { return }
        let sources = self.fetchedResultsController.fetchedObjects ?? []
        let hasOtherSources = sources.contains { $0.identifier != Source.altStoreIdentifier }
        
        if !hasOtherSources
        {
            // Show placeholder view
            
            self.placeholderView.isHidden = false
            self.collectionView.alwaysBounceVertical = false
            
            self.setEditing(false, animated: true)
        }
        else
        {
            self.placeholderView.isHidden = true
            self.collectionView.alwaysBounceVertical = true
        }
    }
    
    @objc func showInstallingAppToastView(_ notification: Notification)
    {
        guard let app = notification.object as? StoreApp else { return }
        self._installingApp = app
        
        let text = String(format: NSLocalizedString("Downloading %@…", comment: ""), app.name)        
        let toastView = ToastView(text: text, detailText: NSLocalizedString("Tap to view progress.", comment: ""))
        toastView.addTarget(self, action: #selector(SourcesViewController.showAppDetail), for: .touchUpInside)
        toastView.show(in: self)
    }
    
    @objc func showAppDetail()
    {
        guard let app = self._installingApp else { return }
        self._installingApp = nil
        
        let appViewController = AppViewController.makeAppViewController(app: app)
        self.navigationController?.pushViewController(appViewController, animated: true)
    }
}

extension SourcesViewController
{
    override func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath)
    {
        // UIKit can already have reassigned the cell during a batch update.
        guard collectionView.indexPath(for: cell) == nil else { return }
        let key = ObjectIdentifier(cell)
        self.summaryJobs.removeValue(forKey: key)?.cancel()
        self.visibleIconRequests.cancel(key)
        self.representedSourceIDs.removeValue(forKey: key)
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath)
    {
        self.collectionView.deselectItem(at: indexPath, animated: true)
        
        guard let source = self.source(at: indexPath) else { return }
        self.showSourceDetails(for: source)
    }
}

extension SourcesViewController: UICollectionViewDataSourcePrefetching
{
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath])
    {
        for path in indexPaths {
            guard let id = self.dataSource.itemIdentifier(for: path),
                  let source = self.liveSource(with: id),
                  let url = source.effectiveIconURL else { continue }
            self.prefetchedSourceIDs[path] = id
            guard ImagePipeline.shared.cache[url] == nil, !self.iconWarmups.contains(id) else { continue }
            self.iconWarmups.start(id) { _ in
                _ = try? await ImagePipeline.shared.image(for: url)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath])
    {
        for path in indexPaths {
            // Cancellation refers to the identity captured at prefetch time,
            // never the row that moved into that index after a sort.
            guard let id = self.prefetchedSourceIDs.removeValue(forKey: path),
                  !self.prefetchedSourceIDs.values.contains(id) else { continue }
            self.iconWarmups.cancel(id)
        }
    }
}

extension SourcesViewController: NSFetchedResultsControllerDelegate
{
    func controllerWillChangeContent(_ controller: NSFetchedResultsController<NSFetchRequestResult>)
    {
        self.frcReconfigureIDs.removeAll()
    }

    func controllerDidChangeContent(_ controller: NSFetchedResultsController<NSFetchRequestResult>)
    {
        // FRC paths describe Default order, not the displayed sort order.
        // Reconcile membership by ID instead of forwarding its index updates.
        let changed = self.frcReconfigureIDs
        self.frcReconfigureIDs.removeAll()
        self.applySourceSnapshot(reconfiguring: changed)
        self.scheduleCatalogSummaryRefresh()
    }

    func controller(_ controller: NSFetchedResultsController<NSFetchRequestResult>, didChange anObject: Any,
                    at indexPath: IndexPath?, for type: NSFetchedResultsChangeType, newIndexPath: IndexPath?)
    {
        guard let source = anObject as? Source else { return }
        if type == .update || type == .move { self.frcReconfigureIDs.insert(source.objectID) }
    }
}

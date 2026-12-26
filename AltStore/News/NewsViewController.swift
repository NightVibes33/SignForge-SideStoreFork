//
//  NewsViewController.swift
//  AltStore
//
//  Created by Riley Testut on 8/29/19.
//  Copyright © 2019 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import Combine
import CoreData

import Nuke

private final class AppBannerFooterView: UICollectionReusableView
{
    let bannerView = AppBannerView(frame: .zero)
    let tapGestureRecognizer = UITapGestureRecognizer(target: nil, action: nil)
    
    var publisherTint: UIColor?
    func refreshTheme() {
        bannerView.tintColor = ThemeManager.shared.configuration.isClassicAppearance ? publisherTint : .themePrimary
    }

    let iconRequest = ReusableArtworkRequest()
    private(set) var representedAppID: NSManagedObjectID?

    func represent(_ id: NSManagedObjectID?)
    {
        self.iconRequest.cancel()
        self.representedAppID = id
        publisherTint = nil
        self.bannerView.isHidden = id == nil
        self.bannerView.iconImageView.image = nil
        self.bannerView.iconImageView.isIndicatingActivity = false
        self.bannerView.button.progress = nil
    }

    override func prepareForReuse()
    {
        super.prepareForReuse()
        self.represent(nil)
    }

    override init(frame: CGRect)
    {
        super.init(frame: frame)
        
        self.addGestureRecognizer(self.tapGestureRecognizer)
        
        self.bannerView.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.bannerView)
        
        NSLayoutConstraint.activate([
            self.bannerView.topAnchor.constraint(equalTo: self.topAnchor),
            self.bannerView.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            self.bannerView.leadingAnchor.constraint(equalTo: self.layoutMarginsGuide.leadingAnchor),
            self.bannerView.trailingAnchor.constraint(equalTo: self.layoutMarginsGuide.trailingAnchor)
        ])
    }
    
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - News feed layout
// News has one FRC section per article. The generic count accessor recomputes
// the entire aggregate item count on every section query, making flow layout's
// full traversal quadratic. Read the current FRC section count directly here;
// let the base class perform an initial fetch if the sections aren't loaded.
private final class NewsFeedDataSource: FetchedResultsCollectionViewPrefetchingDataSource<NewsItem, UIImage> {
    override func contentView(_ contentView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        guard let sections = fetchedResultsController.sections else {
            return super.contentView(contentView, numberOfItemsInSection: section)
        }
        guard sections.indices.contains(section) else { return 0 }
        let count = sections[section].numberOfObjects
        return liveFetchLimit > 0 ? min(count, liveFetchLimit) : count
    }

    override func isValidIndexPath(_ indexPath: IndexPath) -> Bool {
        guard self.contentView != nil else { return false }
        guard let sections = fetchedResultsController.sections else { return super.isValidIndexPath(indexPath) }
        guard sections.indices.contains(indexPath.section), indexPath.item >= 0 else { return false }
        let count = sections[indexPath.section].numberOfObjects
        return indexPath.item < (liveFetchLimit > 0 ? min(count, liveFetchLimit) : count)
    }
}

private struct NewsLayoutKey: Equatable {
    let width, leftMargin, rightMargin, leftInset, rightInset: CGFloat
    let textCategory: String
}

// MARK: - News size cache (Foundation only)
private final class NewsSizingCache<Key: AnyObject> {
    struct Inputs: Equatable {
        let title, caption: String
        let hasImage: Bool
        let width, left, right: CGFloat
        let textCategory: String
    }
    private final class Entry: NSObject {
        let inputs: Inputs
        let size: CGSize
        init(_ inputs: Inputs, _ size: CGSize) { self.inputs = inputs; self.size = size }
    }
    private let entries = NSCache<Key, Entry>()
    init() { entries.countLimit = 2048 }
    func removeAll() { entries.removeAllObjects() }
    func size(for key: Key, inputs: Inputs) -> CGSize? {
        guard let entry = entries.object(forKey: key), entry.inputs == inputs else { return nil }
        return entry.size
    }
    func store(_ size: CGSize, for key: Key, inputs: Inputs) {
        entries.setObject(Entry(inputs, size), forKey: key)
    }
}
// MARK: - End News size cache

class NewsViewController: UICollectionViewController
{
    // Nil == Show news from all sources.
    var source: Source?
    
    private lazy var dataSource = self.makeDataSource()
    private lazy var placeholderView = PlaceholderView(frame: .zero)
    private var retryButton: UIButton!
    
    private var prototypeCell: NewsCollectionViewCell!
    private var prototypeWidthConstraint: NSLayoutConstraint!
    private var sizingGeometry: NewsLayoutKey?
    
    // Cache
    private let cachedCellSizes = NewsSizingCache<NSManagedObjectID>()
    private var appliedLayoutGeometry: NewsLayoutKey?
    private var adjustedHorizontalInsets: [CGFloat]?
    private var pendingPositionSnapshot: ViewPositionSnapshot?
    private var lastSnapshotLeftInset: CGFloat = 0
    private var isReconcilingLayout = false
    private var cancellables = Set<AnyCancellable>()
    
    init?(source: Source?, coder: NSCoder)
    {
        self.source = source
        
        super.init(coder: coder)
        
        self.initialize()
    }
    
    required init?(coder: NSCoder)
    {
        super.init(coder: coder)
        
        self.initialize()
    }
    
    private func initialize()
    {
        NotificationCenter.default.addObserver(self, selector: #selector(NewsViewController.importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
    }
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(self, selector: #selector(NewsViewController.handleDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTheme), name: ThemeManager.themeDidChangeNotification, object: nil)
        
        self.prototypeCell = NewsCollectionViewCell.instantiate(with: NewsCollectionViewCell.nib)
        self.prototypeCell.contentView.translatesAutoresizingMaskIntoConstraints = false
        
        // Need to add dummy constraint + layout subviews before we can remove Interface Builder's width constraint.
        self.prototypeCell.widthAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        self.prototypeCell.layoutIfNeeded()
        
        let constraints = self.prototypeCell.constraintsAffectingLayout(for: .horizontal)
        for constraint in constraints where constraint.identifier?.contains("Encapsulated-Layout-Width") == true
        {
            self.prototypeCell.removeConstraint(constraint)
        }
        
        // One width constraint per sizing cell, not an add/remove cycle per article.
        self.prototypeWidthConstraint = self.prototypeCell.contentView.widthAnchor.constraint(equalToConstant: 1)
        self.prototypeWidthConstraint.isActive = true

        self.collectionView.dataSource = self.dataSource
        self.collectionView.prefetchDataSource = self.dataSource
        self.dataSource.contentView = self.collectionView
        
        self.collectionView.register(NewsCollectionViewCell.nib, forCellWithReuseIdentifier: CellContentGenericCellIdentifier)
        self.collectionView.register(AppBannerFooterView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: "AppBanner")
        
        #if !os(tvOS)
        self.registerForPreviewing(with: self, sourceView: self.collectionView)
        
        let refreshControl = UIRefreshControl(frame: .zero)
        refreshControl.addTarget(self, action: #selector(NewsViewController.updateSources), for: .primaryActionTriggered)
        self.collectionView.refreshControl = refreshControl
        #endif
        
        self.retryButton = UIButton(type: .system)
        self.retryButton.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
        self.retryButton.setTitle(NSLocalizedString("Try Again", comment: ""), for: .normal)
        self.retryButton.addTarget(self, action: #selector(NewsViewController.updateSources), for: .primaryActionTriggered)
        self.placeholderView.stackView.addArrangedSubview(self.retryButton)
        
        refreshTheme()
        self.preparePipeline()
        self.update()
    }

    @objc private func refreshTheme() {
        let custom = !ThemeManager.shared.configuration.isClassicAppearance
        collectionView.backgroundColor = .themeBackground
        view.tintColor = .themePrimary
        retryButton?.tintColor = .themePrimary
        placeholderView.textLabel.textColor = .themeText
        placeholderView.detailTextLabel.textColor = .themeSecondaryText
        #if !os(tvOS)
        collectionView.refreshControl?.tintColor = .themePrimary
        #endif

        // An item-specific bar appearance otherwise wins over the user's global navigation color.
        if !custom, let source = self.source {
            let tintColor = source.effectiveTintColor ?? .altPrimary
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
        }
        
        else {
            #if !os(tvOS)
            navigationItem.standardAppearance = nil
            navigationItem.scrollEdgeAppearance = nil
            #endif
        }
        for case let cell as NewsCollectionViewCell in collectionView.visibleCells { cell.refreshTheme() }
        for case let footer as AppBannerFooterView in collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
            footer.refreshTheme()
        }
    }
    
    override func viewWillLayoutSubviews()
    {
        super.viewWillLayoutSubviews()
        
        if self.collectionView.contentInset.bottom != 20
        {
            // Triggers collection view update in iOS 13, which crashes if we do it in viewDidLoad()
            // since the database might not be loaded yet.
            self.collectionView.contentInset.bottom = 20
        }
    }
    
    // Real memory pressure may evict cached sizes; normal scrolling must not.
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        self.cachedCellSizes.removeAll()
    }

    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView)
    {
        // Large-title collapse and pull-to-refresh change the *vertical*
        // adjusted inset on every animation frame. Article sizes depend only
        // on width and horizontal geometry, so don't re-layout the feed.
        let horizontal = [scrollView.adjustedContentInset.left, scrollView.adjustedContentInset.right]
        guard adjustedHorizontalInsets != horizontal else { return }
        adjustedHorizontalInsets = horizontal
        self.viewIfLoaded?.setNeedsLayout()
    }

    override func viewDidLayoutSubviews()
    {
        super.viewDidLayoutSubviews()
        self.applyPhoneTitleMargin()
        
        // Sidebar show/hide, rotation and Dynamic Type genuinely change cell
        // dimensions. Apply those changes once rather than invalidating on
        // every vertical safe-area adjustment while the title collapses.
        let geometry = self.layoutGeometry()
        guard !self.isReconcilingLayout else { return }
        guard geometry != self.appliedLayoutGeometry else {
            self.reconcileCellMargins()
            return
        }

        let isInitialPass = self.appliedLayoutGeometry == nil
        self.appliedLayoutGeometry = geometry
        if isInitialPass {
            self.refreshHorizontalMargins()
            return
        }

        let snapshot = self.pendingPositionSnapshot ?? ViewPositionSnapshot(roots: self.collectionView.visibleLayoutRoots)
        self.pendingPositionSnapshot = nil

        // Cached entries already check width, margins and Dynamic Type.
        // Keep valid entries instead of dropping the entire cache.
        self.isReconcilingLayout = true
        UIView.performWithoutAnimation {
            self.refreshHorizontalMargins()
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
        }
        self.isReconcilingLayout = false
        snapshot.animateToCurrent(label: "News")
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator)
    {
        super.viewWillTransition(to: size, with: coordinator)
        
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in
            self?.view.setNeedsLayout()
        }
    }
    
    override func viewLayoutMarginsDidChange()
    {
        super.viewLayoutMarginsDidChange()
        self.view.setNeedsLayout()
    }
    
    override func viewSafeAreaInsetsDidChange()
    {
        super.viewSafeAreaInsetsDidChange()
        
        guard self.viewIfLoaded?.window != nil, self.appliedLayoutGeometry != nil else { return }
        let left = self.view.safeAreaInsets.left
        guard abs(left - self.lastSnapshotLeftInset) > 0.5 else { return }
        self.lastSnapshotLeftInset = left
        debugLog("[SidebarAnimation] News: horizontal safe area changed, left inset \(left)")
        self.pendingPositionSnapshot = ViewPositionSnapshot(roots: self.collectionView.visibleLayoutRoots)
    }
}

private extension NewsViewController
{
    /// Coming back from the background or a window resize can leave cells configured with margins from a transient layout.
    @objc func handleDidBecomeActive()
    {
        self.view.setNeedsLayout()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.view.setNeedsLayout() }
    }
    
    func layoutGeometry() -> NewsLayoutKey {
        let (left, right) = UIView.contentMargins(from: self.view)
        let inset = self.collectionView.adjustedContentInset
        return NewsLayoutKey(width: self.collectionView.availableItemWidth, leftMargin: left,
                             rightMargin: right, leftInset: inset.left, rightInset: inset.right,
                             textCategory: self.traitCollection.preferredContentSizeCategory.rawValue)
    }

    /// A reused cell can retain old margins. Heal only that visible view:
    /// animation-time width differences alone don't warrant a full layout.
    func reconcileCellMargins()
    {
        let (left, right) = UIView.contentMargins(from: self.view)
        for cell in self.collectionView.visibleCells where
            abs(cell.contentView.layoutMargins.left - left) > 0.5 ||
            abs(cell.contentView.layoutMargins.right - right) > 0.5 {
            cell.contentView.applyHorizontalMargins(from: self.view)
        }

        for footer in self.collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) where
            abs(footer.layoutMargins.left - left) > 0.5 ||
            abs(footer.layoutMargins.right - right) > 0.5 {
            footer.applyHorizontalMargins(from: self.view)
        }
    }

    func refreshHorizontalMargins()
    {
        for cell in self.collectionView.visibleCells
        {
            cell.contentView.applyHorizontalMargins(from: self.view)
        }
        
        for footerView in self.collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter)
        {
            footerView.applyHorizontalMargins(from: self.view)
        }
    }
    
    func preparePipeline()
    {
        AppManager.shared.$updateSourcesResult
            .receive(on: RunLoop.main) // Delay to next run loop so we receive _current_ value (not previous value).
            .sink { [weak self] _ in
                self?.update()
            }
            .store(in: &self.cancellables)
    }
    
    func makeDataSource() -> FetchedResultsCollectionViewPrefetchingDataSource<NewsItem, UIImage>
    {
        let fetchRequest = NewsItem.sortedFetchRequest(for: self.source)
        let context = self.source?.managedObjectContext ?? DatabaseManager.shared.viewContext
        
        // Use fetchedResultsController to split NewsItems up into sections.
        let fetchedResultsController = NSFetchedResultsController(fetchRequest: fetchRequest, managedObjectContext: context, sectionNameKeyPath: #keyPath(NewsItem.objectID), cacheName: nil)
        
        let dataSource = NewsFeedDataSource(fetchedResultsController: fetchedResultsController)
        // Nuke owns the shared persistent cache. Limit this additional decoded
        // UIImage cache so scanning many news articles can't retain every image.
        dataSource.prefetchItemCache.countLimit = 16
        dataSource.proxy = self
        dataSource.cellConfigurationHandler = { [weak self] (cell, newsItem, indexPath) in
            guard let self else { return }
            
            let cell = cell as! NewsCollectionViewCell
            cell.contentView.applyHorizontalMargins(from: self.view)
            
            cell.titleLabel.text = newsItem.title
            cell.captionLabel.text = newsItem.caption
            cell.configureTheme(articleTint: newsItem.tintColor)
            
            cell.imageView.image = nil
            
            if newsItem.imageURL != nil
            {
                cell.imageView.isIndicatingActivity = true
                cell.imageView.isHidden = false
            }
            else
            {
                cell.imageView.isIndicatingActivity = false
                cell.imageView.isHidden = true
            }
            
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = (cell.titleLabel.text ?? "") + ". " + (cell.captionLabel.text ?? "")
            
            if newsItem.storeApp != nil || newsItem.externalURL != nil
            {
                cell.accessibilityTraits.insert(.button)
            }
            else
            {
                cell.accessibilityTraits.remove(.button)
            }
        }
        // The story card is a 3:2 preview. Decode an appropriately sized
        // thumbnail directly (Nuke uses ImageIO downsampling), not the
        // publisher's potentially enormous full-resolution image.
        #if os(tvOS)
        let maximumStoryPixels: Float = 2048
        #else
        let maximumStoryPixels: Float = UIDevice.current.userInterfaceIdiom == .pad ? 2048 : 1536
        #endif
        dataSource.prefetchHandler = { (newsItem, indexPath) in
            guard let imageURL = newsItem.imageURL else { return nil }
            var request = ImageRequest(url: imageURL)
            request.thumbnail = .init(maxPixelSize: maximumStoryPixels)
            return try await ImagePipeline.shared.image(for: request)
        }
        dataSource.prefetchCompletionHandler = { (cell, image, indexPath, error) in
            let cell = cell as! NewsCollectionViewCell
            cell.imageView.isIndicatingActivity = false
            cell.imageView.image = image
            
            if let error = error
            {
                debugLog("Error loading image: \(error)")
            }
        }
        
        dataSource.placeholderView = self.placeholderView
        
        return dataSource
    }
    
    @objc func updateSources()
    {
        AppManager.shared.updateAllSources() { result in
            #if !os(tvOS)
            self.collectionView.refreshControl?.endRefreshing()
            #endif
            
            guard case .failure(let error) = result else { return }
            
            if self.dataSource.itemCount > 0
            {
                let toastView = ToastView(error: error)
                toastView.addTarget(nil, action: #selector(TabBarController.presentSources), for: .touchUpInside)
                toastView.show(in: self)
            }
        }
    }
    
    func update()
    {
        switch AppManager.shared.updateSourcesResult
        {
        case nil:
            self.placeholderView.textLabel.isHidden = true
            self.placeholderView.detailTextLabel.isHidden = false
            
            self.placeholderView.detailTextLabel.text = NSLocalizedString("Loading...", comment: "")
            
            self.retryButton.isHidden = true
            self.placeholderView.activityIndicatorView.startAnimating()
            
        case .failure(let error):
            self.placeholderView.textLabel.isHidden = false
            self.placeholderView.detailTextLabel.isHidden = false
            
            self.placeholderView.textLabel.text = NSLocalizedString("Unable to Fetch News", comment: "")
            self.placeholderView.detailTextLabel.text = error.localizedDescription
            
            self.retryButton.isHidden = false
            self.placeholderView.activityIndicatorView.stopAnimating()
            
        case .success:
            self.placeholderView.textLabel.isHidden = true
            self.placeholderView.detailTextLabel.isHidden = true
            
            self.retryButton.isHidden = true
            self.placeholderView.activityIndicatorView.stopAnimating()
        }
    }
}

private extension NewsViewController
{
    @objc func handleTapGesture(_ gestureRecognizer: UITapGestureRecognizer)
    {
        guard let footerView = gestureRecognizer.view as? UICollectionReusableView else { return }
        
        let indexPaths = self.collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionFooter)
        
        guard let indexPath = indexPaths.first(where: { (indexPath) -> Bool in
            let supplementaryView = self.collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionFooter, at: indexPath)
            return supplementaryView == footerView
        }) else { return }
        
        let item = self.dataSource.item(at: indexPath)
        guard let storeApp = item.storeApp else { return }
        
        let appViewController = AppViewController.makeAppViewController(app: storeApp)
        self.navigationController?.pushViewController(appViewController, animated: true)
    }
    
    @objc func performAppAction(_ sender: PillButton)
    {
        let point = self.collectionView.convert(sender.center, from: sender.superview)
        let indexPaths = self.collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionFooter)
        
        guard let indexPath = indexPaths.first(where: { (indexPath) -> Bool in
            let supplementaryView = self.collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionFooter, at: indexPath)
            return supplementaryView?.frame.contains(point) ?? false
        }) else { return }
        
        let app = self.dataSource.item(at: indexPath)
        guard let storeApp = app.storeApp else { return }
        
        // if let installedApp = storeApp.installedApp, !installedApp.isUpdateAvailable
        if let installedApp = storeApp.installedApp, !installedApp.hasUpdate
        {
            self.open(installedApp)
        }
        else
        {
            self.install(storeApp)
        }
    }
    
    func updateVisibleFooters(for appID: NSManagedObjectID, _ update: (AppBannerFooterView) -> Void)
    {
        for case let footer as AppBannerFooterView in self.collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter)
            where footer.representedAppID == appID
        {
            update(footer)
        }
    }
    // MARK: - End current News footer routing

    func install(_ storeApp: StoreApp)
    {
        let appID = storeApp.objectID
        let bundleIdentifier = storeApp.bundleIdentifier
        InstallAppDialog.present(storeApp: storeApp, from: self) { [weak self] in
            guard let self, !storeApp.isDeleted, storeApp.managedObjectContext != nil else { return }
            let previousProgress = AppManager.shared.installationProgress(for: storeApp)
            guard previousProgress == nil else {
                previousProgress?.cancel()
                return
            }
            
            if let installedApp = storeApp.installedApp, installedApp.hasUpdate
            {
                let progress = AppManager.shared.update(installedApp, presentingViewController: self, completionHandler: finish(_:))
                self.updateVisibleFooters(for: appID) { $0.bannerView.button.progress = progress }
            }
            else
            {
                let group = AppManager.shared.install(
                    .app(storeApp),
                    presentingViewController: self,
                    completionHandler: finish(_:)
                )
                self.updateVisibleFooters(for: appID) { $0.bannerView.button.progress = group.progress }
            }
            
            func finish(_ result: Result<InstalledApp, Error>) -> Void
            {
                DispatchQueue.main.async {
                    switch result
                    {
                    case .failure(let error) where error is CancellationError: break // Ignore
                    case .failure(let error):
                        let toastView = ToastView(error: error)
                        toastView.opensErrorLog = true
                        toastView.show(in: self)

                    case .success: debugLog("Installed app: \(bundleIdentifier)")
                    }
                    
                    guard !storeApp.isDeleted, storeApp.managedObjectContext != nil else { return }
                    self.updateVisibleFooters(for: appID) { footer in
                        footer.bannerView.configure(for: storeApp)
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

private extension NewsViewController
{
    @objc func importApp(_ notification: Notification)
    {
        self.presentedViewController?.dismiss(animated: true, completion: nil)
    }
}

extension NewsViewController
{
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath)
    {
        let newsItem = self.dataSource.item(at: indexPath)
        
        if let externalURL = newsItem.externalURL
        {
            self.openWebURL(externalURL, preferredTintColor: ThemeManager.shared.configuration.isClassicAppearance ? newsItem.tintColor : .themePrimary)
        }
        else if let storeApp = newsItem.storeApp
        {
            let appViewController = AppViewController.makeAppViewController(app: storeApp)
            self.navigationController?.pushViewController(appViewController, animated: true)
        }
    }
    
    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView
    {
        let item = self.dataSource.item(at: indexPath)
        
        let footerView = collectionView.dequeueReusableSupplementaryView(ofKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: "AppBanner", for: indexPath) as! AppBannerFooterView
        footerView.represent(item.storeApp?.objectID)
        guard let storeApp = item.storeApp else { return footerView }
        
        footerView.applyHorizontalMargins(from: self.view)
        
        footerView.bannerView.button.isIndicatingActivity = false
        footerView.bannerView.configure(for: storeApp)
        
        footerView.publisherTint = storeApp.tintColor
        footerView.refreshTheme()
        footerView.bannerView.button.addTarget(self, action: #selector(NewsViewController.performAppAction(_:)), for: .primaryActionTriggered)
        footerView.tapGestureRecognizer.removeTarget(self, action: #selector(NewsViewController.handleTapGesture(_:)))
        footerView.tapGestureRecognizer.addTarget(self, action: #selector(NewsViewController.handleTapGesture(_:)))
        
        footerView.bannerView.iconImageView.isIndicatingActivity = true
        let iconURL = storeApp.iconURL
        var request = ImageRequest(url: iconURL, priority: .high)
        request.thumbnail = .init(maxPixelSize: 256)
        let iconRequest = request
        footerView.iconRequest.start(load: { try await ImagePipeline.shared.image(for: iconRequest) }) { [weak footerView] result in
            footerView?.bannerView.iconImageView.isIndicatingActivity = false
            footerView?.bannerView.iconImageView.image = try? result.get()
        }

        return footerView
    }
}

extension NewsViewController: UICollectionViewDelegateFlowLayout
{
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize
    {        
        let item = self.dataSource.item(at: indexPath)
        let id = item.objectID
        let geometry = self.layoutGeometry()
        let inputs = NewsSizingCache<NSManagedObjectID>.Inputs(
            title: item.title, caption: item.caption, hasImage: item.imageURL != nil,
            width: geometry.width, left: geometry.leftMargin, right: geometry.rightMargin,
            textCategory: geometry.textCategory)
        if let previousSize = self.cachedCellSizes.size(for: id, inputs: inputs)
        {
            return previousSize
        }

        if self.sizingGeometry != geometry {
            self.sizingGeometry = geometry
            self.prototypeWidthConstraint.constant = geometry.width
            self.prototypeCell.contentView.applyHorizontalMargins(from: self.view)
            self.prototypeCell.updateTitleFont()
        }
        // Sizing requires text, image visibility and width only. The full cell
        // configuration used to set up accessibility, apply the theme, process
        // publisher tint, inspect the storeApp relationship and start a spinner
        // for *every* article merely to measure its dimensions.
        self.prototypeCell.titleLabel.text = inputs.title
        self.prototypeCell.captionLabel.text = inputs.caption
        self.prototypeCell.imageView.isHidden = !inputs.hasImage
        var size = self.prototypeCell.contentView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        size.width = geometry.width
        self.cachedCellSizes.store(size, for: id, inputs: inputs)
        return size
    }
    
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, referenceSizeForFooterInSection section: Int) -> CGSize
    {
        guard self.dataSource.contentView(collectionView, numberOfItemsInSection: section) > 0 else {
            return .zero
        }
        
        let item = self.dataSource.item(at: IndexPath(row: 0, section: section))
        
        if item.storeApp != nil
        {
            return CGSize(width: 88, height: 88)
        }
        else
        {
            return .zero
        }
    }
    
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, insetForSectionAt section: Int) -> UIEdgeInsets
    {
        var insets = UIEdgeInsets(top: 30, left: 0, bottom: 13, right: 0)
        
        if section == 0
        {
            insets.top = 10
        }
        
        return insets
    }
}

#if !os(tvOS)
extension NewsViewController: UIViewControllerPreviewingDelegate
{
    @available(iOS, deprecated: 13.0)
    func previewingContext(_ previewingContext: UIViewControllerPreviewing, viewControllerForLocation location: CGPoint) -> UIViewController?
    {
        if let indexPath = self.collectionView.indexPathForItem(at: location), let cell = self.collectionView.cellForItem(at: indexPath)
        {
            // Previewing news item.
            
            previewingContext.sourceRect = cell.frame
            
            let newsItem = self.dataSource.item(at: indexPath)
            
            if let externalURL = newsItem.externalURL
            {
                return self.makeWebViewController(for: externalURL, preferredTintColor: ThemeManager.shared.configuration.isClassicAppearance ? newsItem.tintColor : .themePrimary)
            }
            else if let storeApp = newsItem.storeApp
            {
                let appViewController = AppViewController.makeAppViewController(app: storeApp)
                return appViewController
            }
            
            return nil
        }
        else
        {
            // Previewing app banner (or nothing).
            
            let indexPaths = self.collectionView.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionFooter)
            
            guard let indexPath = indexPaths.first(where: { (indexPath) -> Bool in
                let layoutAttributes = self.collectionView.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionFooter, at: indexPath)
                return layoutAttributes?.frame.contains(location) ?? false
            }) else { return nil }
            
            guard let layoutAttributes = self.collectionView.layoutAttributesForSupplementaryElement(ofKind: UICollectionView.elementKindSectionFooter, at: indexPath) else { return nil }
            previewingContext.sourceRect = layoutAttributes.frame
            
            let item = self.dataSource.item(at: indexPath)
            guard let storeApp = item.storeApp else { return nil }
            
            let appViewController = AppViewController.makeAppViewController(app: storeApp)
            return appViewController
        }
    }
    
    @available(iOS, deprecated: 13.0)
    func previewingContext(_ previewingContext: UIViewControllerPreviewing, commit viewControllerToCommit: UIViewController)
    {
        if viewControllerToCommit is AppViewController
        {
            self.navigationController?.pushViewController(viewControllerToCommit, animated: true)
        }
        else
        {
            self.present(viewControllerToCommit, animated: true, completion: nil)
        }
    }
}
#endif

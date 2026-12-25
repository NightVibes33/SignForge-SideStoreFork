//
//  AddSourceViewController.swift
//  AltStore
//
//  Created by Riley Testut on 9/26/23.
//  Copyright © 2023 Riley Testut. All rights reserved.
//

@preconcurrency import UIKit
import CoreData
import Combine

import Nuke

private extension UIAction.Identifier
{
    static let addSource = UIAction.Identifier("io.sidestore.AddSource")
}

private typealias SourcePreviewResult = (sourceURL: URL, result: Result<Managed<Source>, Error>)

extension AddSourceViewController
{
    private enum Section: Int
    {
        case add
        case preview
        case recommended
    }
    
    private enum ReuseID: String
    {
        case textFieldCell = "TextFieldCell"
        case placeholderFooter = "PlaceholderFooter"
    }
    
    private class ViewModel: ObservableObject
    {
        /* Pipeline */
        @Published
        var sourceAddress: String = ""
        
        @Published
        var sourceURLs: [URL] = []

        @Published
        var sourcePreviewResults: [SourcePreviewResult] = []
        
        
        /* State */
        @Published
        var isLoadingPreview: Bool = false
        
        @Published
        var isShowingPreviewStatus: Bool = false
    }
}

class AddSourceViewController: UICollectionViewController 
{
    private var stagedForAdd: LinkedHashMap<Source, Bool> = LinkedHashMap()
    private var commitState = SourceCommitState()
    private var hasPressedReturn = false
    
    private lazy var dataSource = self.makeDataSource()
    private lazy var addSourceDataSource = self.makeAddSourceDataSource()
    private lazy var sourcePreviewDataSource = self.makeSourcePreviewDataSource()
    private lazy var recommendedSourcesDataSource = self.makeRecommendedSourcesDataSource()
    
    private var fetchRecommendedSourcesOperation: UpdateKnownSourcesOperation?
    private var fetchRecommendedSourcesResult: Result<Void, Error>?
    private var _fetchRecommendedSourcesContext: NSManagedObjectContext?
    
    private let viewModel = ViewModel()
    private var cancellables: Set<AnyCancellable> = []
    
    override func viewDidLoad()
    {
        super.viewDidLoad()
                
        self.navigationController?.isModalInPresentation = true
        self.navigationController?.view.tintColor = .altPrimary
        
        let layout = self.makeLayout()
        self.collectionView.collectionViewLayout = layout
        
        self.collectionView.register(AddSourceBannerCell.self, forCellWithReuseIdentifier: CellContentGenericCellIdentifier)
        self.collectionView.register(AddSourceTextFieldCell.self, forCellWithReuseIdentifier: ReuseID.textFieldCell.rawValue)
        
        self.collectionView.register(UICollectionViewListCell.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: UICollectionView.elementKindSectionHeader)
        self.collectionView.register(UICollectionViewListCell.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: UICollectionView.elementKindSectionFooter)
        self.collectionView.register(PlaceholderCollectionReusableView.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter, withReuseIdentifier: ReuseID.placeholderFooter.rawValue)
        
        self.collectionView.backgroundColor = .altBackground
        self.collectionView.keyboardDismissMode = .onDrag
        
        self.collectionView.dataSource = self.dataSource
        self.collectionView.prefetchDataSource = self.dataSource
        self.dataSource.contentView = self.collectionView
        
        self.startPipeline()
    }
    
    override func viewWillAppear(_ animated: Bool)
    {
        super.viewWillAppear(animated)
        
        if self.fetchRecommendedSourcesOperation == nil
        {
            self.fetchRecommendedSources()
        }
    }
}

private extension AddSourceViewController
{
    func makeLayout() -> UICollectionViewCompositionalLayout
    {
        let layoutConfig = UICollectionViewCompositionalLayoutConfiguration()
        layoutConfig.contentInsetsReference = .safeArea
        
        let layout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] (sectionIndex, layoutEnvironment) -> NSCollectionLayoutSection? in
            
            guard let self, let section = Section(rawValue: sectionIndex) else { return nil }
            switch section
            {
            case .add:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(44))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                
                let groupSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(44))
                let group = NSCollectionLayoutGroup.horizontal(layoutSize: groupSize, subitems: [item])
                
                let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(20))
                let headerItem = NSCollectionLayoutBoundarySupplementaryItem(layoutSize: headerSize, elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
                
                let layoutSection = NSCollectionLayoutSection(group: group)
                layoutSection.interGroupSpacing = 10
                layoutSection.boundarySupplementaryItems = [headerItem]
                return layoutSection
                
            case .preview:
                var configuration = UICollectionLayoutListConfiguration(appearance: .grouped)
                #if !os(tvOS)
                configuration.showsSeparators = false
                #endif
                configuration.backgroundColor = .clear
                
                if !self.viewModel.sourceURLs.isEmpty && self.viewModel.isShowingPreviewStatus
                {
                    let error = self.currentPreviewFailure()
                    configuration.footerMode = (self.viewModel.isLoadingPreview || error != nil) ? .supplementary : .none
                }
                else
                {
                    configuration.footerMode = .none
                }
                
                let layoutSection = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: layoutEnvironment)
                return layoutSection
                
            case .recommended:
                var configuration = UICollectionLayoutListConfiguration(appearance: .grouped)
                #if !os(tvOS)
                configuration.showsSeparators = false
                #endif
                configuration.backgroundColor = .clear
                
                switch self.fetchRecommendedSourcesResult
                {
                case nil:
                    configuration.headerMode = .supplementary
                    configuration.footerMode = .supplementary
                    
                case .failure: configuration.footerMode = .supplementary
                case .success: configuration.headerMode = .supplementary
                }
                
                let layoutSection = NSCollectionLayoutSection.list(using: configuration, layoutEnvironment: layoutEnvironment)
                return layoutSection
            }
        }, configuration: layoutConfig)
        
        return layout
    }
    
    func makeDataSource() -> CompositeCollectionViewPrefetchingDataSource<Source, UIImage>
    {
        let dataSource = CompositeCollectionViewPrefetchingDataSource<Source, UIImage>(dataSources: [self.addSourceDataSource, 
                                                                                                        self.sourcePreviewDataSource,
                                                                                                        self.recommendedSourcesDataSource])
        dataSource.proxy = self
        return dataSource
    }
    
    func makeAddSourceDataSource() -> DynamicCollectionViewPrefetchingDataSource<Source, UIImage>
    {
        let dataSource = DynamicCollectionViewPrefetchingDataSource<Source, UIImage>()
        dataSource.numberOfSectionsHandler = { 1 }
        dataSource.numberOfItemsHandler = { _ in 1 }
        dataSource.cellIdentifierHandler = { _ in ReuseID.textFieldCell.rawValue }
        dataSource.dynamicCellConfigurationHandler = { [weak self] cell, indexPath in
            guard let self else { return }
            
            let cell = cell as! AddSourceTextFieldCell
            cell.contentView.applyHorizontalMargins(from: self.view)
            
            cell.textField.delegate = self
            
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            
            // Configuring this cell repeatedly must not accumulate subscriptions.
            cell.textField.removeTarget(self, action: #selector(self.sourceAddressChanged(_:)), for: .editingChanged)
            cell.textField.addTarget(self, action: #selector(self.sourceAddressChanged(_:)), for: .editingChanged)
        }
        
        return dataSource
    }
    
    func makeSourcePreviewDataSource() -> ArrayCollectionViewPrefetchingDataSource<Source, UIImage>
    {
        let dataSource = ArrayCollectionViewPrefetchingDataSource<Source, UIImage>(items: [])
        dataSource.cellConfigurationHandler = { [weak self] cell, source, indexPath in
            guard let self else { return }
            
            let cell = cell as! AddSourceBannerCell
            self.configure(cell, with: source)
        }
        dataSource.prefetchHandler = { (source, indexPath) in
            guard let imageURL = source.effectiveIconURL else { return nil }
            return try await ImagePipeline.shared.image(for: imageURL)
        }
        dataSource.prefetchCompletionHandler = { (cell, image, indexPath, error) in
            let cell = cell as! AppBannerCollectionViewCell
            cell.bannerView.iconImageView.isIndicatingActivity = false
            cell.bannerView.iconImageView.image = image
            
            if let error = error
            {
                debugLog("Error loading image: \(error)")
            }
        }
        
        return dataSource
    }
    
    func makeRecommendedSourcesDataSource() -> ArrayCollectionViewPrefetchingDataSource<Source, UIImage>
    {
        let dataSource = ArrayCollectionViewPrefetchingDataSource<Source, UIImage>(items: [])
        dataSource.cellConfigurationHandler = { [weak self] cell, source, indexPath in
            guard let self else { return }
            
            let cell = cell as! AddSourceBannerCell
            self.configure(cell, with: source)
        }
        dataSource.prefetchHandler = { (source, indexPath) in
            guard let imageURL = source.effectiveIconURL else { return nil }
            return try await ImagePipeline.shared.image(for: imageURL)
        }
        dataSource.prefetchCompletionHandler = { (cell, image, indexPath, error) in
            let cell = cell as! AppBannerCollectionViewCell
            cell.bannerView.iconImageView.isIndicatingActivity = false
            cell.bannerView.iconImageView.image = image
            
            if let error = error
            {
                debugLog("Error loading image: \(error)")
            }
        }
        
        return dataSource
    }
}

private extension AddSourceViewController
{
    func startPipeline()
    {
        /* Pipeline */
        
        // Map UITextField text -> URLs
        self.viewModel.$sourceAddress
            .map { [weak self] in
                guard let self else { return [] }
                
                // Preserve order of parsed URLs
                let lines = $0.split(whereSeparator: { $0.isWhitespace })
                                .map(String.init)
                                .compactMap(self.sourceURL)
                
                return NSOrderedSet(array: lines).array as! [URL] // de-duplicate while preserving order
            }
            .assign(to: &self.viewModel.$sourceURLs)

        let showPreviewStatusPublisher = self.viewModel.$isShowingPreviewStatus
            .filter { $0 == true }
        
        let sourceURLsPublisher = self.viewModel.$sourceURLs
            .removeDuplicates()
            .debounce(for: 0.2, scheduler: RunLoop.main)
            .receive(on: RunLoop.main)
            .map { [weak self] sourceURLs in
                // Only set sourcePreviewResult to nil if sourceURL actually changes.
                self?.viewModel.sourcePreviewResults = []
                return sourceURLs
            }
        
        // Map URL -> Source Preview
        Publishers.CombineLatest(sourceURLsPublisher, showPreviewStatusPublisher.prepend(false))
            .receive(on: RunLoop.main)
            .map { $0.0 }
            .removeDuplicates()
            .map { [weak self] (sourceURLs: [URL]) -> AnyPublisher<[SourcePreviewResult?], Never> in
                guard let self else { return Just([]).eraseToAnyPublisher() }
                
                self.viewModel.isLoadingPreview = true
                
                // Creating the Future starts a fetch immediately. Build it only when
                // flatMap grants this URL a slot, not when the text field is parsed.
                return SourcePreviewBatch.ordered(sourceURLs) { [weak self] url in
                    guard let self else { return Just<SourcePreviewResult?>(nil).eraseToAnyPublisher() }
                    return self.fetchSourcePreview(sourceURL: url).eraseToAnyPublisher()
                }
            }
            .switchToLatest()
            .sink { [weak self] sourcePreviewResults in
                self?.viewModel.isLoadingPreview = false
                self?.viewModel.sourcePreviewResults = sourcePreviewResults.compactMap{$0}
            }
            .store(in: &self.cancellables)
        
        /* Update UI */
        Publishers.CombineLatest(self.viewModel.$isLoadingPreview.removeDuplicates(),
                                 self.viewModel.$isShowingPreviewStatus.removeDuplicates())
        .sink { [weak self] _ in
            guard let self else { return }
            
            guard self.viewModel.isShowingPreviewStatus else { return }
            
            // @Published fires _before_ property is updated, so wait until next run loop.
            DispatchQueue.main.async {
                self.collectionView.performBatchUpdates {
                    let indexPath = IndexPath(item: 0, section: Section.preview.rawValue)
                    
                    if let footerView = self.collectionView.supplementaryView(forElementKind: UICollectionView.elementKindSectionFooter, at: indexPath) as? PlaceholderCollectionReusableView
                    {
                        self.configure(footerView, with: self.viewModel.sourcePreviewResults)
                    }
                    
                    let context = UICollectionViewLayoutInvalidationContext()
                    context.invalidateSupplementaryElements(ofKind: UICollectionView.elementKindSectionFooter, at: [indexPath])
                    self.collectionView.collectionViewLayout.invalidateLayout(with: context)
                }
            }
        }
        .store(in: &self.cancellables)
        
        self.viewModel.$sourcePreviewResults
            .map { [weak self] results -> [Source] in
                guard let self else { return [] }
                // The bounded batch already restores input order. Ignore stale URLs
                // during debounce without repeatedly scanning the entire result set.
                let current = Set(self.viewModel.sourceURLs)
                return results.compactMap { entry in
                    guard current.contains(entry.sourceURL),
                          case .success(let managedSource) = entry.result else { return nil }
                    return managedSource.wrappedValue
                }
            }
            .receive(on: RunLoop.main)
            .sink { [weak self] sources in
                self?.updateSourcesPreview(for: sources)
            }
            .store(in: &self.cancellables)

        
        let mergedNotificationPublisher = Publishers.Merge(
            NotificationCenter.default.publisher(for: AppManager.didAddSourceNotification),
            NotificationCenter.default.publisher(for: AppManager.didRemoveSourceNotification)
        )
        .receive(on: RunLoop.main)
        .share() // Shares the upstream publisher with multiple subscribers
        
        // Update recommended sources section when sources are added/removed
        mergedNotificationPublisher
            .compactMap { notification -> String? in
                guard let source = notification.object as? Source,
                      let context = source.managedObjectContext
                else { return nil }
                
                let sourceID = context.performAndWait { source.identifier }
                return sourceID
            }
            .compactMap { [dataSource = recommendedSourcesDataSource] sourceID -> IndexPath? in
                guard let index = dataSource.items.firstIndex(where: { $0.identifier == sourceID }) else { return nil }
                
                let indexPath = IndexPath(item: index, section: Section.recommended.rawValue)
                return indexPath
            }
            .sink { [weak self] indexPath in
                // Added or removed a recommended source, so make sure to update its state.
                self?.collectionView.reloadItems(at: [indexPath])
            }
            .store(in: &self.cancellables)
        
        // Update previews section when sources are added/removed
//        mergedNotificationPublisher
//            .sink { [weak self] _ in
//                // reload the entire of previews section to get latest state
//                self?.collectionView.reloadSections(IndexSet(integer: Section.preview.rawValue))
//            }
//            .store(in: &self.cancellables)
        
        mergedNotificationPublisher
            .compactMap { notification -> String? in
                guard let source = notification.object as? Source,
                      let context = source.managedObjectContext
                else { return nil }
                return context.performAndWait { source.identifier }
            }
            .compactMap { [weak self] sourceID -> IndexPath? in
                guard let dataSource = self?.sourcePreviewDataSource,
                      let index = dataSource.items.firstIndex(where: { $0.identifier == sourceID })
                else { return nil }
                return IndexPath(item: index, section: Section.preview.rawValue)
            }
            .sink { [weak self] indexPath in
                self?.collectionView.reloadItems(at: [indexPath])
            }
            .store(in: &self.cancellables)
    }
    
    @objc func sourceAddressChanged(_ field: UITextField) {
        viewModel.sourceAddress = field.text ?? ""
    }

    func sourceURL(from address: String) -> URL?
    {
        guard let sourceURL = URL(string: address) else { return nil }
        
        // URLs without hosts are OK (e.g. localhost:8000)
        // guard sourceURL.host != nil else { return }
        
        guard let scheme = sourceURL.scheme else {
            let sanitizedURL = URL(string: "https://" + address)
            return sanitizedURL
        }
        
        guard scheme.lowercased() != "localhost" else {
            let sanitizedURL = URL(string: "http://" + address)
            return sanitizedURL
        }
        
        return sourceURL
    }
    
    func fetchSourcePreview(sourceURL: URL) -> some Publisher<SourcePreviewResult?, Never>
    {
        let context = DatabaseManager.shared.persistentContainer.newBackgroundSavingViewContext()
        
        var fetchOperation: FetchSourceOperation?
        return Future<Source, Error> { promise in
            do {
                fetchOperation = try AppManager.shared.fetchSource(sourceURL: sourceURL, managedObjectContext: context) { result in
                    promise(result)
                }
            } catch {
                promise(.failure(error))
            }
        }
        .receive(on: RunLoop.main)
        .map { source in
            let result = SourcePreviewResult(sourceURL, .success(Managed(wrappedValue: source)))
            return result
        }
        .catch { error in
            debugLog("Failed to fetch source for URL \(sourceURL). \(error.localizedDescription)")
            
            let result = SourcePreviewResult(sourceURL, .failure(error))
            return Just<SourcePreviewResult?>(result)
        }
        .handleEvents(receiveCancel: {
            fetchOperation?.cancel()
        })
    }
    
    func updateSourcesPreview(for sources: [Source]) {
        // Calculate changes needed to go from current items to new items
        let currentItemCount = self.sourcePreviewDataSource.items.count
        let newItemCount = sources.count
        
        var changes: [CellContentChange] = []
        
        if currentItemCount == 0 && newItemCount > 0 {
            // Insert all items if we currently have none
            for i in 0..<newItemCount {
                let indexPath = IndexPath(row: i, section: 0)
                let change = CellContentChange(type: .insert,
                                                currentIndexPath: nil,
                                                destinationIndexPath: indexPath)
                changes.append(change)
            }
        } else if currentItemCount > 0 && newItemCount == 0 {
            // Delete all items if we're going to have none
            for i in 0..<currentItemCount {
                let indexPath = IndexPath(row: i, section: 0)
                let change = CellContentChange(type: .delete,
                                                currentIndexPath: indexPath,
                                                destinationIndexPath: nil)
                changes.append(change)
            }
        } else if currentItemCount != newItemCount {
            // If counts differ, do a section update
            let change = CellContentChange(type: .update, sectionIndex: 0)
            changes = [change]
        } else {
            // Update existing items in place
            for i in 0..<newItemCount {
                let indexPath = IndexPath(row: i, section: 0)
                let change = CellContentChange(type: .update,
                                                currentIndexPath: indexPath,
                                                destinationIndexPath: indexPath)
                changes.append(change)
            }
        }
        
        self.sourcePreviewDataSource.setItems(sources, with: changes)
        
        if currentItemCount > 0 || newItemCount > 0 {
            self.collectionView.collectionViewLayout.invalidateLayout()
        }
    }
}

private extension AddSourceViewController
{
    func configure(_ cell: AddSourceBannerCell, with source: Source)
    {
        cell.represent(source)
        cell.bannerView.style = .source
        cell.layoutMargins.top = 5
        cell.layoutMargins.bottom = 5
        cell.applyHorizontalMargins(from: self.view)
        cell.contentView.backgroundColor = .altBackground
        
        cell.bannerView.configure(for: source)
        cell.bannerView.subtitleLabel.numberOfLines = 2
        
        cell.bannerView.iconImageView.image = nil
        cell.bannerView.iconImageView.isIndicatingActivity = true
        
        cell.bannerView.button.setTitle(nil, for: .normal)
        cell.bannerView.button.setImage(nil, for: .normal)
        cell.bannerView.button.isEnabled = false
        cell.bannerView.button.imageView?.contentMode = .scaleAspectFit
        cell.bannerView.button.contentHorizontalAlignment = .fill // Fill entire button with imageView
        cell.bannerView.button.contentVerticalAlignment = .fill
        cell.bannerView.button.configuration = nil
        cell.bannerView.button.tintColor = .clear
        cell.bannerView.button.isHidden = false
        
        // mark the button with label (useful for accessibility and for UITests)
        cell.bannerView.button.accessibilityIdentifier = "add"
        
        self.updateButtonIcon(for: source, in: cell)

        let action = UIAction(identifier: .addSource) { [weak self, weak cell, weak source] _ in
            guard let self, let cell, let source,
                  cell.statusRequest.represents(ObjectIdentifier(source)),
                  cell.bannerView.button.isEnabled, !self.commitState.isActive,
                  !source.isDeleted, source.managedObjectContext != nil else { return }

            self.stagedForAdd[source, default: false].toggle()
            self.updateButtonIcon(for: source, in: cell)
        }
        cell.bannerView.button.addAction(action, for: .primaryActionTriggered)
    }

    func updateButtonIcon(for source: Source, in cell: AddSourceBannerCell)
    {
        let representedID = ObjectIdentifier(source)
        guard let token = cell.statusRequest.begin(for: representedID) else { return }
        cell.statusTask?.cancel()
        cell.bannerView.button.isEnabled = false
        cell.statusTask = Task(priority: .userInitiated) { @MainActor [weak self, weak cell] in
            var isSourceAlreadyPersisted = false
            do {
                isSourceAlreadyPersisted = try await source.isAdded()
            } catch is CancellationError {
                return
            } catch {
                debugLog("Failed to determine if source is added. \(error)")
            }

            // A reusable cell or its status request may have changed while awaiting the database.
            guard !Task.isCancelled, let self, let cell,
                  cell.statusRequest.owns(token, for: representedID) else { return }
            cell.statusTask = nil
            let config = UIImage.SymbolConfiguration(scale: .medium)
            let isStaged = self.stagedForAdd[source] == true
            let symbol = (isStaged || isSourceAlreadyPersisted) ? "checkmark.circle.fill" : "plus.circle.fill"
            let tint: UIColor = isSourceAlreadyPersisted ? .green : .white
            let icon = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(tint, renderingMode: .alwaysOriginal)
            cell.bannerView.button.setImage(icon, for: .normal)
            cell.bannerView.button.isEnabled = !isSourceAlreadyPersisted
        }
    }

    func currentPreviewFailure() -> Error? {
        let current = Set(viewModel.sourceURLs)
        return SourcePreviewBatch.firstFailure(viewModel.sourcePreviewResults, current: current)
    }

    func configure(_ footerView: PlaceholderCollectionReusableView, with _: [SourcePreviewResult?])
    {
        guard self.viewModel.isShowingPreviewStatus else {
            footerView.placeholderView.textLabel.text = nil
            footerView.placeholderView.textLabel.isHidden = true
            footerView.placeholderView.activityIndicatorView.stopAnimating()
            return
        }
        
        footerView.placeholderView.stackView.isLayoutMarginsRelativeArrangement = false
        
        footerView.placeholderView.textLabel.textColor = .secondaryLabel
        footerView.placeholderView.textLabel.font = .preferredFont(forTextStyle: .subheadline)
        footerView.placeholderView.textLabel.textAlignment = .center
        
        footerView.placeholderView.detailTextLabel.isHidden = true
        
        let firstFailure = self.viewModel.isLoadingPreview ? nil : self.currentPreviewFailure()
        let label = footerView.placeholderView.textLabel
        label.text = firstFailure.map { ($0 as NSError).localizedDebugDescription ?? $0.localizedDescription }
        label.isHidden = firstFailure == nil
        if self.viewModel.isLoadingPreview {
            footerView.placeholderView.activityIndicatorView.startAnimating()
        } else {
            footerView.placeholderView.activityIndicatorView.stopAnimating()
        }
    }
    
    func fetchRecommendedSources()
    {
        debugLog("[AddSourceViewController] Fetching recommended sources started (spinner shown)...")
        let finish: @MainActor (Result<[Source], Error>) -> Void = { [weak self] result in
            guard let self else { return }
            self.fetchRecommendedSourcesResult = result.map { _ in () }
            let sources = (try? result.get()) ?? []
            let sectionUpdate = CellContentChange(type: .update, sectionIndex: 0)
            self.recommendedSourcesDataSource.setItems(sources, with: [sectionUpdate])
        }

        self.fetchRecommendedSourcesOperation = AppManager.shared.updateKnownSources { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                guard case .success((let defaults, _)) = result else {
                    if case .failure(let error) = result { finish(.failure(error)) }
                    return
                }
                let urls = defaults.compactMap { $0.sourceURL }
                let context = DatabaseManager.shared.persistentContainer.newBackgroundSavingViewContext()
                self._fetchRecommendedSourcesContext = context
                let group = DispatchGroup()
                var batch = RecommendedSourceResults<Source>()
                for url in urls {
                    group.enter()
                    let record: @MainActor (Result<Source, Error>) -> Void = { result in
                        batch.record(result, for: url)
                        group.leave()
                    }
                    do {
                        _ = try AppManager.shared.fetchSource(sourceURL: url, managedObjectContext: context) { result in
                            DispatchQueue.main.async { record(result) }
                        }
                    } catch {
                        record(.failure(error))
                    }
                }
                group.notify(queue: .main) { finish(batch.orderedResult(for: urls)) }
            }
        }
    }
    
    @IBAction func commitChanges(_ sender: UIBarButtonItem)
    {
        struct StagedSource: Hashable {
            @AsyncManaged var source: Source

            // Conformance for Equatable/Hashable by comparing the underlying source
            static func == (lhs: StagedSource, rhs: StagedSource) -> Bool {
                return lhs.source.identifier == rhs.source.identifier
            }

            func hash(into hasher: inout Hasher) {
                hasher.combine(source)
            }
        }
        
        guard commitState.begin() else { return }
        sender.isEnabled = false
        Task {
            defer {
                self.commitState.end()
                sender.isEnabled = true
            }
            for result in self.viewModel.sourcePreviewResults {
                if case .failure(let error) = result.result {
                    let errorTitle = NSLocalizedString("Unable to Add Source", comment: "")
                    await self.presentAlert(title: errorTitle, message: error.localizedDescription)
                    return
                }
            }
            
            // OK: COMMIT the staged changes now
            // Convert the stagedForAdd dictionary into an array of StagedSource
            let stagedSources: [StagedSource] = self.stagedForAdd.filter { $0.value }
                .map { StagedSource(source: $0.key) }
            
            for staged in stagedSources {
                do
                {
                    // Use the projected value to safely access isRecommended asynchronously
                    let isRecommended = await staged.$source.isRecommended
                    if isRecommended
                    {
                        try await AppManager.shared.add(staged.source, message: nil, presentingViewController: self)
                    }
                    else
                    {
                        // Use default message
                        try await AppManager.shared.add(staged.source, presentingViewController: self)
                    }
                    
                    // remove this kv pair
                    _ = self.stagedForAdd.removeValue(forKey: staged.source)
                }
                catch is CancellationError {
                    self.commitState.recordFailure()
                    break
                }
                catch
                {
                    self.commitState.recordFailure()
                    let errorTitle = NSLocalizedString("Unable to Add Source", comment: "")
                    await self.presentAlert(title: errorTitle, message: error.localizedDescription)
                }
            }
            
            if self.commitState.mayDismiss {
                // finally dismiss the sheet/viewcontroller
                self.dismiss()
            }
        }
    }
    
    func dismiss()
    {
        guard 
            let navigationController = self.navigationController, let presentingViewController = navigationController.presentingViewController
        else { return }
        
        presentingViewController.dismiss(animated: true)
    }
}

private extension AddSourceViewController
{
    @IBSegueAction
    func makeSourceDetailViewController(_ coder: NSCoder, sender: Any?) -> UIViewController?
    {
        guard let source = sender as? Source else { return nil }
        
        let sourceDetailViewController = SourceDetailViewController(source: source, coder: coder)
        sourceDetailViewController?.addedSourceHandler = { [weak self] _ in
            self?.dismiss()
        }
        return sourceDetailViewController
    }
}

extension AddSourceViewController
{
    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) 
    {
        guard Section(rawValue: indexPath.section) != .add else { return }
        
        let source = self.dataSource.item(at: indexPath)
        self.performSegue(withIdentifier: "showSourceDetails", sender: source)
    }
}

extension AddSourceViewController: UICollectionViewDelegateFlowLayout
{
    override func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView
    {
        let section = Section(rawValue: indexPath.section)!
        switch (section, kind)
        {
        case (.add, UICollectionView.elementKindSectionHeader):
            let headerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! UICollectionViewListCell
            
            var configuation = UIListContentConfiguration.cell()
            configuation.text = NSLocalizedString("Enter a source's URL below, or add one of the recommended sources.", comment: "")
            configuation.textProperties.color = .secondaryLabel
            
            headerView.contentConfiguration = configuation
            
            return headerView
            
        case (.preview, UICollectionView.elementKindSectionFooter):
            let footerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: ReuseID.placeholderFooter.rawValue, for: indexPath) as! PlaceholderCollectionReusableView
            
            self.configure(footerView, with: self.viewModel.sourcePreviewResults)
            
            return footerView
                        
        case (.recommended, UICollectionView.elementKindSectionHeader):
            let headerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! UICollectionViewListCell
            
            var configuation = UIListContentConfiguration.groupedHeader()
            configuation.text = NSLocalizedString("Recommended Sources", comment: "")
            configuation.textProperties.color = .secondaryLabel
            
            headerView.contentConfiguration = configuation
            
            return headerView
            
        case (.recommended, UICollectionView.elementKindSectionFooter):
            let footerView = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: ReuseID.placeholderFooter.rawValue, for: indexPath) as! PlaceholderCollectionReusableView
            
            footerView.placeholderView.stackView.spacing = 15
            footerView.placeholderView.stackView.directionalLayoutMargins.top = 20
            footerView.placeholderView.stackView.isLayoutMarginsRelativeArrangement = true
            
            if let result = self.fetchRecommendedSourcesResult, case .failure(let error) = result
            {
                footerView.placeholderView.textLabel.isHidden = false
                footerView.placeholderView.textLabel.font = UIFont.preferredFont(forTextStyle: .headline)
                footerView.placeholderView.textLabel.text = NSLocalizedString("Unable to Load Recommended Sources", comment: "")
                
                footerView.placeholderView.detailTextLabel.isHidden = false
                footerView.placeholderView.detailTextLabel.text = error.localizedDescription
                
                footerView.placeholderView.activityIndicatorView.stopAnimating()
            }
            else
            {
                footerView.placeholderView.textLabel.isHidden = true
                footerView.placeholderView.detailTextLabel.isHidden = true
                
                footerView.placeholderView.activityIndicatorView.startAnimating()
            }
            
            return footerView
            
        default: fatalError()
        }
    }
}

extension AddSourceViewController: UITextFieldDelegate
{
    func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool 
    {
        self.hasPressedReturn = false
        self.viewModel.isShowingPreviewStatus = false
        return true
    }
    
    func textFieldShouldReturn(_ textField: UITextField) -> Bool
    {
        self.hasPressedReturn = true
        textField.resignFirstResponder()
        return false
    }
    
    func textFieldDidEndEditing(_ textField: UITextField) 
    {
        if self.hasPressedReturn
        {
            self.viewModel.isShowingPreviewStatus = true
        }
    }
}


// The same tap cannot start a second add batch; failed entries remain staged for retry.
private struct SourceCommitState {
    private(set) var isActive = false
    private var hadFailure = false
    var mayDismiss: Bool { isActive && !hadFailure }

    mutating func begin() -> Bool {
        guard !isActive else { return false }
        isActive = true
        hadFailure = false
        return true
    }
    mutating func recordFailure() { hadFailure = true }
    mutating func end() { isActive = false }
}

// One cancellable, demand-limited batch per pasted address list.
private enum SourcePreviewBatch {
    static func ordered<Input, Output>(_ inputs: [Input], make: @escaping (Input) -> AnyPublisher<Output, Never>) -> AnyPublisher<[Output], Never> {
        inputs.enumerated().publisher
            .flatMap(maxPublishers: .max(4)) { entry in
                make(entry.element).map { (entry.offset, $0) }
            }
            .collect()
            .map { $0.sorted { $0.0 < $1.0 }.map { $0.1 } }
            .eraseToAnyPublisher()
    }

    static func firstFailure<Value>(_ results: [(sourceURL: URL, result: Result<Value, Error>)], current: Set<URL>) -> Error? {
        for entry in results where current.contains(entry.sourceURL) {
            if case .failure(let error) = entry.result { return error }
        }
        return nil
    }
}

// Result order follows the recommended URL list, not network completion or a
// feed's redirected/canonical URL. Record and read only on the caller's main queue.
private struct RecommendedSourceResults<Value> {
    private var values: [URL: Value] = [:]
    private var firstError: Error?

    mutating func record(_ result: Result<Value, Error>, for url: URL) {
        switch result {
        case .success(let value): values[url] = value
        case .failure(let error): if firstError == nil { firstError = error }
        }
    }

    func orderedResult(for urls: [URL]) -> Result<[Value], Error> {
        let ordered = urls.compactMap { values[$0] }
        if ordered.isEmpty, let firstError { return .failure(firstError) }
        return .success(ordered)
    }
}

// Each request is bound to both the represented model instance and this status
// generation, not the row's position (which can be reused after any await).
private struct SourceButtonRequest<ID: Hashable> {
    private var representedID: ID?
    private var token: UUID?

    mutating func represent(_ id: ID) {
        representedID = id
        token = nil
    }

    func represents(_ id: ID) -> Bool { representedID == id }

    mutating func begin(for id: ID) -> UUID? {
        guard represents(id) else { return nil }
        let request = UUID()
        token = request
        return request
    }

    func owns(_ request: UUID, for id: ID) -> Bool {
        represents(id) && token == request
    }

    mutating func clear() {
        representedID = nil
        token = nil
    }
}

private final class AddSourceBannerCell: AppBannerCollectionViewCell {
    var statusRequest = SourceButtonRequest<ObjectIdentifier>()
    var statusTask: Task<Void, Never>?

    func represent(_ source: Source) {
        resetStatus()
        statusRequest.represent(ObjectIdentifier(source))
    }

    private func resetStatus() {
        statusTask?.cancel()
        statusTask = nil
        statusRequest.clear()
        bannerView.button.removeAction(identifiedBy: .addSource, for: .primaryActionTriggered)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetStatus()
    }

    deinit { statusTask?.cancel() }
}

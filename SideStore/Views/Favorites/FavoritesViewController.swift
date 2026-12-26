//
// FavoritesViewController.swift
// SideStore
//

@preconcurrency import UIKit
@preconcurrency import CoreData
import SwiftUI

/// Fresh instance for either the Settings route or the optional tab. The
/// actual app-details controller stays UIKit and uses the existing native
/// pledge, update, compatibility and installation handling.
@MainActor
final class FavoritesViewController: UIViewController {
    private let catalog = FavoritesCatalog()

    init() {
        super.init(nibName: nil, bundle: nil)
        title = NSLocalizedString("Favorites", comment: "")
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        title = NSLocalizedString("Favorites", comment: "")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .themeBackground

        let favorites = FavoritesView(catalog: catalog) { [weak self] key in
            self?.openDetails(key)
        }
        let host = UIHostingController(rootView: favorites.sideStoreThemedContent())
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sourceChanged(_:)), name: AppManager.didFetchSourceNotification, object: nil)
        center.addObserver(self, selector: #selector(sourceChanged(_:)), name: AppManager.didAddSourceNotification, object: nil)
        center.addObserver(self, selector: #selector(sourceChanged(_:)), name: AppManager.didRemoveSourceNotification, object: nil)
        center.addObserver(self, selector: #selector(sourceChanged(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(catalogContextChanged(_:)), name: .NSManagedObjectContextObjectsDidChange, object: DatabaseManager.shared.viewContext)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        catalog.setActive(true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        catalog.setActive(false)
    }

    @objc nonisolated private func sourceChanged(_ notification: Notification) {
        // Source completion may be posted from its background context.
        Task { @MainActor [weak self] in self?.catalog.refresh(force: true) }
    }

    @objc private func catalogContextChanged(_ notification: Notification) {
        // This observer is restricted to the main view context. While away,
        // defer all availability checks until the user returns to Favorites.
        guard catalog.isActive else { return }
        if notification.userInfo?[NSInvalidatedAllObjectsKey] != nil {
            catalog.refresh(force: true)
            return
        }
        let changedKeys = [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey,
                           NSRefreshedObjectsKey, NSInvalidatedObjectsKey]
        for key in changedKeys {
            guard let objects = notification.userInfo?[key] as? Set<NSManagedObject> else { continue }
            if objects.contains(where: { $0 is InstalledApp || $0 is StoreApp || $0 is Source }) {
                catalog.refresh(force: true)
                return
            }
        }
    }

    private func openDetails(_ key: FavoriteKey) {
        guard FavoritesManager.shared.contains(key),
              DatabaseManager.shared.isStarted, let navigationController,
              navigationController.topViewController === self else {
            presentUnavailable()
            return
        }

        do {
            // Re-resolve inside the main context immediately before opening
            // details. A removed/replaced source or ambiguous match is never
            // silently substituted with another source's app.
            guard let live = try FavoriteCatalogReader.liveApp(key, in: DatabaseManager.shared.viewContext) else {
                presentUnavailable()
                return
            }
            let details = AppViewController.makeAppViewController(app: live)
            navigationController.pushViewController(details, animated: true)
        } catch {
            presentUnavailable()
        }
    }

    private func presentUnavailable() {
        catalog.refresh(force: true)
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: NSLocalizedString("App unavailable", comment: ""),
                                      message: NSLocalizedString("This saved app could not be found in its original source. Your favorite has been kept.", comment: ""),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        present(alert, animated: true)
    }
}

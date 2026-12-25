//
//  CoreDataHelper.swift
//  SideStore
//
//  Created by Magesh K on 02/01/25.
//

import Foundation
import CoreData

enum CoreDataHelper {
    static func exportCoreDataStore() async throws -> URL {
        let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        return try await export(container: DatabaseManager.shared.persistentContainer,
                                to: documents.appendingPathComponent("ExportedCoreDataStores", isDirectory: true))
    }

    /// An export represents committed state. Never replace, migrate, or detach the live store.
    /// Publish the complete directory in one move so sidecar/external files stay with the snapshot.
    static func export(container: NSPersistentContainer, to directory: URL) async throws -> URL {
        let coordinator = container.persistentStoreCoordinator
        return try await coordinator.perform {
            let stores = coordinator.persistentStores
            guard stores.count == 1, let store = stores.first, store.type == NSSQLiteStoreType, let source = store.url else {
                throw NSError(domain: "CoreDataExport", code: 4, userInfo: [
                    NSLocalizedDescriptionKey: NSLocalizedString("Expected one open SQLite database to export.", comment: "")
                ])
            }
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let id = UUID().uuidString
            let staging = directory.appendingPathComponent(".pending-" + id, isDirectory: true)
            let published = directory.appendingPathComponent("Snapshot-" + id, isDirectory: true)
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: staging) }

            let target = staging.appendingPathComponent(source.lastPathComponent)
            let snapshot = NSPersistentStoreCoordinator(managedObjectModel: container.managedObjectModel)
            try snapshot.replacePersistentStore(at: target, destinationOptions: nil,
                                                withPersistentStoreFrom: source, sourceOptions: store.options,
                                                ofType: NSSQLiteStoreType)
            // Validate the copy (not just file existence) before it becomes visible.
            // Core Data can give the unnamed default a private display name. Pass nil
            // unless this is actually one of the model's named configurations.
            let configuration = container.managedObjectModel.configurations.contains(store.configurationName) ? store.configurationName : nil
            let verification = try snapshot.addPersistentStore(ofType: NSSQLiteStoreType,
                                                               configurationName: configuration,
                                                               at: target, options: [NSReadOnlyPersistentStoreOption: true])
            try snapshot.remove(verification)
            try fm.moveItem(at: staging, to: published)
            return published.appendingPathComponent(source.lastPathComponent)
        }
    }
}

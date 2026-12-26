//
//  ImportExport.swift
//  SideStore
//
//  Created by Magesh K on 07/01/25.
//  Copyright © 2025 SideStore. All rights reserved.
//


@preconcurrency import UIKit
import SideSign
import CryptoKit
import CommonCrypto
import UniformTypeIdentifiers
import Darwin
#if !os(tvOS)
import ObjectiveC
#endif

// MARK: - Backup import transaction (Foundation and Darwin only)
enum BackupImportTransaction {
    // These are the two required roots validated by SideBackup on restore.
    // Each may legitimately be empty. An unrelated, empty or truncated input
    // must not rotate away a good backup simply because it unpacked cleanly.
    static func validateAppLayout(at candidate: URL) throws {
        let app = candidate.appendingPathComponent("App")
        for root in [app, app.appendingPathComponent("Documents"), app.appendingPathComponent("Library")] {
            let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: root.path])
            }
        }
    }

    // An injected exchange supports failure-path tests; production uses the
    // same-volume atomic directory exchange, never deleting an original first.
    static func exchange(_ lhs: URL, _ rhs: URL) throws {
        let code: Int32 = lhs.withUnsafeFileSystemRepresentation { from in
            rhs.withUnsafeFileSystemRepresentation { to in
                guard let from = from, let to = to else { return EINVAL }
                return Darwin.renamex_np(from, to, UInt32(RENAME_SWAP)) == 0 ? 0 : errno
            }
        }
        guard code == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
    }

    struct RecoveryNeeded: LocalizedError {
        let preservedDirectory: URL
        var errorDescription: String? {
            "The imported backup could not be published or rolled back. The original snapshot has been preserved in \(preservedDirectory.lastPathComponent)."
        }
    }

    private struct Checkpoint: Codable {
        let currentName: String
        let previousName: String
        let original: String
        let incoming: String
        let previous: String?
    }

    private static let operationLock = NSRecursiveLock()
    private static func identity(_ url: URL, _ manager: FileManager) throws -> String {
        var info = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return EINVAL }
            return Darwin.lstat(path, &info) == 0 ? 0 : errno
        }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CocoaError(.fileReadCorruptFile) }
        return "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
    }

    // Only finish an interrupted first swap when all recorded directory identities
    // still match. Older unjournaled stages, external changes and ambiguous stages
    // are preserved, never recursively cleaned up on startup.
    static func recoverInterrupted(current: URL, previous: URL, manager: FileManager = .default) throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        let parent = current.deletingLastPathComponent()
        guard manager.fileExists(atPath: parent.path) else { return }
        let stages = try manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        for stage in stages where stage.lastPathComponent.hasPrefix(".import-backup-") {
            guard UUID(uuidString: String(stage.lastPathComponent.dropFirst(".import-backup-".count))) != nil,
                  let attrs = try? stage.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attrs.isDirectory == true, attrs.isSymbolicLink != true else { continue }
            let journal = stage.appendingPathComponent("checkpoint.json")
            guard let data = try? Data(contentsOf: journal),
                  let record = try? JSONDecoder().decode(Checkpoint.self, from: data),
                  record.currentName == current.lastPathComponent, record.previousName == previous.lastPathComponent else { continue }
            let candidate = stage.appendingPathComponent("snapshot")
            guard (try? identity(current, manager)) == record.incoming,
                  (try? identity(candidate, manager)) == record.original else { continue }
            if let expected = record.previous {
                guard (try? identity(previous, manager)) == expected else {
                    throw RecoveryNeeded(preservedDirectory: stage)
                }
                try exchange(candidate, previous)
                // candidate now holds the older backup. Leave this recovery
                // directory intact; it is not treated as cache.
            } else {
                guard !manager.fileExists(atPath: previous.path) else { throw RecoveryNeeded(preservedDirectory: stage) }
                try manager.moveItem(at: candidate, to: previous)
            }
            // Keep the stranded snapshot, but retire the journal so it cannot
            // be confused with another transaction after later inode reuse.
            try manager.moveItem(at: journal, to: stage.appendingPathComponent("recovered-checkpoint.json"))
        }
    }

    static func replace(current: URL, previous: URL, manager: FileManager = .default,
                        exchange swap: (URL, URL) throws -> Void = BackupImportTransaction.exchange,
                        write: (URL) throws -> Void) throws {
        operationLock.lock()
        defer { operationLock.unlock() }
        try recoverInterrupted(current: current, previous: previous, manager: manager)
        let parent = current.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".import-backup-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        var retainForRecovery = false
        defer { if !retainForRecovery { try? manager.removeItem(at: staging) } }

        let candidate = staging.appendingPathComponent("snapshot", isDirectory: true)
        try manager.createDirectory(at: candidate, withIntermediateDirectories: false)
        // The entire copy/extraction must succeed before either snapshot changes.
        try write(candidate)
        guard manager.fileExists(atPath: current.path) else {
            try manager.moveItem(at: candidate, to: current)
            return  // Preserve an existing N−1 when there is no current backup.
        }

        // Persist what each atomic name currently identifies before switching it.
        // Recovery never trusts absolute paths in a journal.
        let record = try Checkpoint(currentName: current.lastPathComponent, previousName: previous.lastPathComponent,
                                    original: identity(current, manager), incoming: identity(candidate, manager),
                                    previous: manager.fileExists(atPath: previous.path) ? identity(previous, manager) : nil)
        try JSONEncoder().encode(record).write(to: staging.appendingPathComponent("checkpoint.json"), options: .atomic)
        try swap(candidate, current)  // candidate now contains the old current.
        do {
            if manager.fileExists(atPath: previous.path) {
                try swap(candidate, previous)  // Only now retire N−1.
            } else {
                try manager.moveItem(at: candidate, to: previous)
            }
        } catch {
            let rotationError = error
            do { try swap(candidate, current) }
            catch {
                retainForRecovery = true
                throw RecoveryNeeded(preservedDirectory: staging)
            }
            throw rotationError
        }
    }
}
// MARK: - End backup import transaction

enum BackupEncryptionError: Error, LocalizedError {
    case invalidPassword
    case decryptionFailed
    case exportPasswordMatchesApplePassword
    case invalidDataFormat
    
    var errorDescription: String? {
        switch self {
        case .invalidPassword:
            return "Invalid password."
        case .decryptionFailed:
            return "Incorrect password or corrupted backup file."
        case .exportPasswordMatchesApplePassword:
            return "File password cannot be the same as Apple ID password stored in secure keychain."
        case .invalidDataFormat:
            return "The backup file format is invalid."
        }
    }
}

class ImportExport {
    private static let backupImportQueue = DispatchQueue(label: "io.sidestore.backup-import", qos: .userInitiated)
    
    #if !os(tvOS)
    public static var documentPickerHandler: DocumentPickerHandler?
    #endif

    private static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let passwordData = Data(password.utf8)
        var derivedKeyData = Data(count: 32)
        
        _ = derivedKeyData.withUnsafeMutableBytes { derivedKeyBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        10000,
                        derivedKeyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        32
                    )
                }
            }
        }
        return SymmetricKey(data: derivedKeyData)
    }

    public static func exportAccount(password: String, includeApplePassword: Bool) throws -> Data {
        guard let email = AuthManager.shared.currentAppleID,
              let activeCert = CertificateManager.shared.activeCertificate,
              let identifier = AnisetteConfigManager.shared.anisetteIdentifier,
              let adiPB = AnisetteConfigManager.shared.anisetteAdiBlob else {
            throw OperationError.invalidParameters("Account or signing data is missing.")
        }
        
        if let applePass = AuthManager.shared.password, password == applePass {
            throw BackupEncryptionError.exportPasswordMatchesApplePassword
        }

        let applePasswordToInclude = includeApplePassword ? AuthManager.shared.password : nil
        let account: ImportedAccount
        if let certPass = activeCert.password {
            account = ImportedAccount(version: ImportedAccount.currentVersion, email: email, password: applePasswordToInclude, certificateData: activeCert.p12Data, certificatePassword: certPass, anisetteIdentifier: identifier, anisetteAdiBlob: adiPB)
        } else {
            account = ImportedAccount(version: ImportedAccount.currentVersion, email: email, password: applePasswordToInclude, certificateData: activeCert.p12Data, anisetteIdentifier: identifier, anisetteAdiBlob: adiPB)
        }

        let jsonData = try Foundation.JSONEncoder().encode(account)
        
        var salt = Data(count: 16)
        let result = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard result == errSecSuccess else {
            throw OperationError.invalidParameters("Failed to generate random salt.")
        }
        
        let key = deriveKey(password: password, salt: salt)
        let sealedBox = try AES.GCM.seal(jsonData, using: key)
        guard let combinedData = sealedBox.combined else {
            throw OperationError.invalidParameters("Encryption payload failed.")
        }
        
        var finalData = Data()
        finalData.append(salt)
        finalData.append(combinedData)
        return finalData
    }

    public static func importAccount(_ encryptedData: Data, filePassword: String) async throws -> ImportedAccount {
        guard encryptedData.count > 16 else {
            throw BackupEncryptionError.invalidDataFormat
        }
        
        let salt = encryptedData.prefix(16)
        let ciphertext = encryptedData.dropFirst(16)
        
        let key = deriveKey(password: filePassword, salt: salt)
        
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: ciphertext)
            let decryptedData = try AES.GCM.open(sealedBox, using: key)
            let account = try Foundation.JSONDecoder().decode(ImportedAccount.self, from: decryptedData)
            
            await AuthManager.shared.signOut()
            AuthManager.shared.currentAppleID = account.email
            if let pass = account.password, !pass.isEmpty {
                AuthManager.shared.password = pass
            }
            AnisetteConfigManager.shared.anisetteAdiBlob = account.anisetteAdiBlob
            AnisetteConfigManager.shared.anisetteIdentifier = account.anisetteIdentifier
            
            let altCert = try CertificateManager.parse(account.certificateData, password: account.certificatePassword)
            try CertificateManager.shared.setActiveCertificate(altCert)
            
            return account
        } catch {
            throw BackupEncryptionError.decryptionFailed
        }
    }
    
    public static func getPreviousBackupURL(_ backupURL: URL) -> URL {
        let backupParentDirectory = backupURL.deletingLastPathComponent()
        let backupName = backupURL.lastPathComponent
        let backupBakURL = backupParentDirectory.appendingPathComponent("\(backupName).bak")
        return backupBakURL
    }
    
    /// Handles importing new backup data into the designated backup directory.
    private static func importBackupContents(from documentPickerURL: URL, to backupURL: URL) throws {
        let fileManager = FileManager.default
        
        // Ensure the backup directory exists.
        if !fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.createDirectory(at: backupURL, withIntermediateDirectories: true, attributes: nil)
        }
        
        debugLog("Backup URL: \(backupURL)")
        debugLog("Document Picker URL: \(documentPickerURL)")
        
        let isDirectory = (try? documentPickerURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        if isDirectory {
            // Enumerate the contents of the selected directory and copy them to the backup directory.
            let selectedContents = try fileManager.contentsOfDirectory(
                at: documentPickerURL,
                includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles
            )
            for itemURL in selectedContents {
                let destinationURL = backupURL.appendingPathComponent(itemURL.lastPathComponent)
                
                // Remove the existing file if it exists at the destination.
                if fileManager.fileExists(atPath: destinationURL.path) {
                    try fileManager.removeItem(at: destinationURL)
                }
                
                // Copy the item.
                try fileManager.copyItem(at: itemURL, to: destinationURL)
            }
        } else if documentPickerURL.pathExtension.lowercased() == "zip" {
            try fileManager.unzipArchive(at: documentPickerURL, to: backupURL)
        } else {
            throw OperationError.invalidParameters("Unsupported backup format: \(documentPickerURL.lastPathComponent)")
        }
    }
    
    public static func importBackup(presentingViewController: UIViewController,
                                    for installedApp: InstalledApp,
                                    isZip: Bool = false,
                                    completionHandler: @escaping (Result<Void, Error>) -> Void){
        guard let backupURL = FileManager.default.backupDirectoryURL(for: installedApp) else {
            return completionHandler(.failure(OperationError.invalidParameters("Error: Backup directory URL not found.")))
        }
        
        let handleSelectedURL: (URL?) -> Void = { selectedURL in
            guard let selectedURL = selectedURL else {
                return completionHandler(.failure( OperationError.cancelled))
            }
            
            // resolve symlinks if any, so that prefix match works
            let appUserDataDir = FileManager.default.documentsDirectory.resolvingSymlinksInPath()
            let tempDir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            let isAllowedPath = selectedURL.resolvingSymlinksInPath().path.hasPrefix(appUserDataDir.path) || selectedURL.resolvingSymlinksInPath().path.hasPrefix(tempDir.path)
            guard isAllowedPath else {
                return completionHandler(.failure(
                    OperationError.forbidden(failureReason: "Selected backup data directory is not within the app's user data directory"))
                )
            }
            
            let accessed = selectedURL.startAccessingSecurityScopedResource()
            Self.backupImportQueue.async {
                defer { if accessed { selectedURL.stopAccessingSecurityScopedResource() } }
                let result: Result<Void, Error>
                do {
                    try BackupImportTransaction.replace(current: backupURL, previous: Self.getPreviousBackupURL(backupURL)) { candidate in
                        try Self.importBackupContents(from: selectedURL, to: candidate)
                        try BackupImportTransaction.validateAppLayout(at: candidate)
                    }
                    debugLog("Backup imported successfully to: \(backupURL.path)")
                    result = .success(())
                } catch {
                    debugLog("Backup Error: \(error)")
                    result = .failure(OperationError.invalidParameters(error.localizedDescription))
                }
                DispatchQueue.main.async { completionHandler(result) }
            }
        }

        #if !os(tvOS)
        let contentTypes: [UTType] = isZip ? [.zip] : [.folder]
        let documentPicker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: isZip)
        documentPicker.allowsMultipleSelection = false
                
        // Create a handler and set it as the delegate
        let handler = DocumentPickerHandler(completion: handleSelectedURL)
        handler.attach(to: documentPicker)
        // Present the picker
        presentingViewController.present(documentPicker, animated: true, completion: nil)
        #else
        TVWebFileTransferManager.shared.startImport(
            acceptedExtensions: ["zip", "backup"],
            title: "Import App Backup",
            presentingVC: presentingViewController
        ) { selectedURL in
            handleSelectedURL(selectedURL)
        }
        #endif
    }
}

#if DEBUG
extension ImportExport {
    static func exportAccountJSON(password: String) -> ImportedAccount? {
        guard let email = AuthManager.shared.currentAppleID,
              let passwordStr = AuthManager.shared.password,
              let activeCert = CertificateManager.shared.activeCertificate,
              let identifier = AnisetteConfigManager.shared.anisetteIdentifier,
              let adiPB = AnisetteConfigManager.shared.anisetteAdiBlob else {
            return nil
        }
        if let certPass = activeCert.password {
            return ImportedAccount(version: ImportedAccount.currentVersion, email: email, password: passwordStr, certificateData: activeCert.p12Data, certificatePassword: certPass, anisetteIdentifier: identifier, anisetteAdiBlob: adiPB)
        } else {
            return ImportedAccount(version: ImportedAccount.currentVersion, email: email, password: passwordStr, certificateData: activeCert.p12Data, anisetteIdentifier: identifier, anisetteAdiBlob: adiPB)
        }
    }

    static func importAccountJSON(from file: URL) async throws {
        _ = file.startAccessingSecurityScopedResource()
        defer { file.stopAccessingSecurityScopedResource() }
        
        let accountData = try Data(contentsOf: file)
        let account = try Foundation.JSONDecoder().decode(ImportedAccount.self, from: accountData)
        
        await AuthManager.shared.signOut()
        AuthManager.shared.currentAppleID = account.email
        AuthManager.shared.password = account.password
        AnisetteConfigManager.shared.anisetteAdiBlob = account.anisetteAdiBlob
        AnisetteConfigManager.shared.anisetteIdentifier = account.anisetteIdentifier
        
        let altCert = try CertificateManager.parse(account.certificateData, password: account.certificatePassword)
        try CertificateManager.shared.setActiveCertificate(altCert)
    }
}
#endif

#if !os(tvOS)
private struct AssociatedKeys {
    static var documentPickerHandler: UInt8 = 0
}


class DocumentPickerHandler: NSObject, UIDocumentPickerDelegate {
    private var completion: ((URL?) -> Void)?

    init(completion: @escaping (URL?) -> Void) {
        self.completion = completion
    }

    func attach(to controller: UIDocumentPickerViewController) {
        objc_setAssociatedObject(controller, &AssociatedKeys.documentPickerHandler, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        controller.delegate = self
    }

    private func finish(on controller: UIDocumentPickerViewController, url: URL?) {
        let callback = completion
        completion = nil
        callback?(url)
        objc_setAssociatedObject(controller, &AssociatedKeys.documentPickerHandler, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(on: controller, url: urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        finish(on: controller, url: nil)
    }
}
#endif

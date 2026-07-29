//
//  TabBarController.swift
//  SignForge
//

import UIKit
import SwiftUI
import UniformTypeIdentifiers
import AltStoreCore

extension TabBarController
{
    private enum Tab: Int
    {
        case signer
        case certificates
        case sources
        case settings
    }
}

final class TabBarController: UITabBarController
{
    private var initialSegue: (identifier: String, sender: Any?)?
    private var _viewDidAppear = false
    private var sourcesViewController: SourcesViewController!

    required init?(coder aDecoder: NSCoder)
    {
        super.init(coder: aDecoder)
        NotificationCenter.default.addObserver(self, selector: #selector(importApp(_:)), name: AppDelegate.importAppDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(presentSources(_:)), name: AppDelegate.addSourceDeepLinkNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(exportFiles(_:)), name: AppDelegate.exportCertificateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(openErrorLog(_:)), name: ToastView.openErrorLogNotification, object: nil)
    }

    override func viewDidLoad()
    {
        super.viewDidLoad()

        guard let controllers = self.viewControllers, controllers.count >= 5,
              let sourcesNavigationController = controllers[1] as? UINavigationController,
              let settingsNavigationController = controllers[4] as? UINavigationController
        else {
            assertionFailure("SignForge storyboard tabs are incomplete.")
            return
        }

        self.sourcesViewController = sourcesNavigationController.viewControllers.first as? SourcesViewController

        let signerController = UIHostingController(rootView: SignForgeSignerView(presentingViewController: self))
        let signerNavigationController = UINavigationController(rootViewController: signerController)
        signerNavigationController.tabBarItem = UITabBarItem(title: "Signer", image: UIImage(systemName: "signature"), selectedImage: UIImage(systemName: "signature"))

        let certificatesController = UIHostingController(rootView: CertificatesView(presentingViewController: self))
        let certificatesNavigationController = UINavigationController(rootViewController: certificatesController)
        certificatesNavigationController.tabBarItem = UITabBarItem(title: "Certificates", image: UIImage(systemName: "key"), selectedImage: UIImage(systemName: "key.fill"))

        sourcesNavigationController.tabBarItem = UITabBarItem(title: "Sources", image: UIImage(systemName: "tray.full"), selectedImage: UIImage(systemName: "tray.full.fill"))
        settingsNavigationController.tabBarItem = UITabBarItem(title: "Settings", image: UIImage(systemName: "gearshape"), selectedImage: UIImage(systemName: "gearshape.fill"))

        self.viewControllers = [signerNavigationController, certificatesNavigationController, sourcesNavigationController, settingsNavigationController]
        self.selectedIndex = Tab.signer.rawValue
    }

    override func viewDidAppear(_ animated: Bool)
    {
        super.viewDidAppear(animated)
        _viewDidAppear = true
        if let (identifier, sender) = self.initialSegue {
            self.initialSegue = nil
            self.performSegue(withIdentifier: identifier, sender: sender)
        }
    }

    override func performSegue(withIdentifier identifier: String, sender: Any?)
    {
        guard _viewDidAppear else {
            self.initialSegue = (identifier, sender)
            return
        }
        super.performSegue(withIdentifier: identifier, sender: sender)
    }

    @objc func presentSources(_ sender: Any)
    {
        if let presentedViewController = self.presentedViewController {
            presentedViewController.dismiss(animated: true) { self.presentSources(sender) }
            return
        }
        if let notification = sender as? Notification,
           let sourceURL = notification.userInfo?[AppDelegate.addSourceDeepLinkURLKey] as? URL {
            self.sourcesViewController?.deepLinkSourceURL = sourceURL
        }
        self.selectedIndex = Tab.sources.rawValue
    }

    @objc func importApp(_ notification: Notification)
    {
        self.selectedIndex = Tab.signer.rawValue
    }

    @objc func openErrorLog(_ notification: Notification)
    {
        self.selectedIndex = Tab.settings.rawValue
    }

    @objc func exportFiles(_ notification: Notification)
    {
        self.selectedIndex = Tab.certificates.rawValue
    }
}

private struct SignForgeSignerView: View
{
    @StateObject private var model: SignForgeSignerModel
    @State private var isSelectingIPA = false

    init(presentingViewController: UIViewController)
    {
        _model = StateObject(wrappedValue: SignForgeSignerModel(presentingViewController: presentingViewController))
    }

    var body: some View
    {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sign and install").font(.largeTitle.bold())
                    Text("Choose an IPA. SignForge handles developer authentication, App IDs, profiles, signing, and installation.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                SwiftUI.Button { isSelectingIPA = true } label: {
                    HStack(spacing: 14) {
                        Image(systemName: model.selectedIPA == nil ? "doc.badge.plus" : "app.fill")
                            .font(.title2)
                            .frame(width: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.selectedIPA?.lastPathComponent ?? "Choose IPA")
                                .font(.headline)
                                .lineLimit(2)
                            Text(model.selectedIPA == nil ? "Unsigned or previously signed IPA" : model.fileSizeText)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(16)
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                if model.isWorking {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ProgressView()
                            Text(model.statusText).fontWeight(.semibold)
                        }
                        ProgressView(value: model.fractionCompleted)
                    }
                }

                if let message = model.resultMessage {
                    Label(message, systemImage: "checkmark.seal.fill")
                        .foregroundColor(.green)
                        .font(.headline)
                }
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.red)
                        .font(.subheadline)
                        .textSelection(.enabled)
                }

                SwiftUI.Button { model.signAndInstall() } label: {
                    Label(model.isWorking ? "Signing..." : "Sign and install", systemImage: "signature")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.selectedIPA == nil || model.isWorking)
            }
            .padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Signer")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $isSelectingIPA, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data], allowsMultipleSelection: false) { result in
            model.handleSelection(result)
        }
    }
}

@MainActor
private final class SignForgeSignerModel: ObservableObject
{
    @Published var selectedIPA: URL?
    @Published var isWorking = false
    @Published var statusText = "Preparing..."
    @Published var fractionCompleted = 0.0
    @Published var errorMessage: String?
    @Published var resultMessage: String?

    weak var presentingViewController: UIViewController?
    private var progressTimer: Timer?

    init(presentingViewController: UIViewController)
    {
        self.presentingViewController = presentingViewController
    }

    var fileSizeText: String
    {
        guard let selectedIPA,
              let values = try? selectedIPA.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize
        else { return "IPA selected" }
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }

    func handleSelection(_ result: Result<[URL], Error>)
    {
        do {
            guard let url = try result.get().first else { return }
            guard url.pathExtension.lowercased() == "ipa" else { throw OperationError.invalidApp }
            selectedIPA = url
            errorMessage = nil
            resultMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func signAndInstall()
    {
        guard let selectedIPA, !isWorking else { return }
        isWorking = true
        statusText = "Reading IPA..."
        fractionCompleted = 0
        errorMessage = nil
        resultMessage = nil

        Task {
            let accessed = selectedIPA.startAccessingSecurityScopedResource()
            defer {
                if accessed { selectedIPA.stopAccessingSecurityScopedResource() }
                stopTrackingProgress()
                isWorking = false
            }
            do {
                _ = try await AppManager.shared.installIPA(at: selectedIPA, presentingViewController: presentingViewController) { progress in
                    Task { @MainActor in
                        self.statusText = "Authenticating, provisioning, and signing..."
                        self.track(progress)
                    }
                }
                fractionCompleted = 1
                resultMessage = "Signed and installed successfully."
            } catch {
                let nsError = error as NSError
                errorMessage = nsError.localizedFailureReason ?? nsError.localizedDescription
            }
        }
    }

    private func track(_ progress: Progress)
    {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self, weak progress] _ in
            guard let self, let progress else { return }
            Task { @MainActor in
                self.fractionCompleted = progress.fractionCompleted
                if progress.isCancelled { self.statusText = "Cancelling..." }
            }
        }
    }

    private func stopTrackingProgress()
    {
        progressTimer?.invalidate()
        progressTimer = nil
    }
}

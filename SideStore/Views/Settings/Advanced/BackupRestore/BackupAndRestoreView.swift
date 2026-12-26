import SwiftUI
import UniformTypeIdentifiers
import CoreData

private extension Color {
    static var settingsRowBackground: Color { Color(uiColor: .themeCard) }
    static var settingsDivider: Color { Color(uiColor: .themeSeparator) }
}

struct BackupAndRestoreView: View {
    @State private var showingImportFilePicker = false
    @State private var pickedImportURL: URL?
    @State private var pendingImportURL: URL?
    @State private var importedData: Data? = nil
    @State private var showingImportPasswordAlert = false
    @State private var importFilePassword = ""
    
    @State private var importedAccount: ImportedAccount? = nil
    @State private var showingApplePasswordAlert = false
    @State private var applePasswordInput = ""
    
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showingMessageAlert = false
    @State private var exportFileURL: URL? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Section 1: Account, Certificate, & Pairing Data
                VStack(alignment: .leading, spacing: 8) {
                    Text("ACCOUNT, CERTIFICATE, & PAIRING DATA")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Color(uiColor: .themeSecondaryText))
                        .padding(.horizontal, 16)
                    
                    VStack(spacing: 0) {
                        SwiftUI.Button(action: {
                            showingImportFilePicker = true
                        }) {
                            HStack(spacing: 12) {
                                Image(systemName: "square.and.arrow.down")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .themeText))
                                Text("Import Account")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(Color(uiColor: .themeText))
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 50)
                        }
                        
                        divider
                        
                        SwiftUI.Button(action: {
                            presentExportAlert()
                        }) {
                            HStack(spacing: 12) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundColor(Color(uiColor: .themeText))
                                Text("Export Account")
                                    .font(.system(size: 17, weight: .bold))
                                    .foregroundColor(Color(uiColor: .themeText))
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 50)
                        }
                    }
                    .background(Color.settingsRowBackground)
                    .cornerRadius(14)
                }
                
                #if os(iOS)
                NavigationLink(destination: SourceListExportView()) {
                    Label("Export Source URLs", systemImage: "list.bullet.rectangle")
                        .foregroundColor(Color(uiColor: .themeText))
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                        .background(Color.settingsRowBackground)
                        .cornerRadius(14)
                }
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .themeBackground).ignoresSafeArea())
        .navigationTitle("Backup & Restore")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .sheet(isPresented: $showingImportFilePicker, onDismiss: {
            // Wait until Files is gone before presenting the next alert.
            pendingImportURL = pickedImportURL
            pickedImportURL = nil
        }) {
            DocumentPickerView(contentTypes: [UTType(filenameExtension: "sideconf") ?? .data]) { url in
                pickedImportURL = url
                showingImportFilePicker = false
            }
        }
        .task(id: pendingImportURL) {
            guard let url = pendingImportURL else { return }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try SelectedImportFile.data(at: url)
                }.value
                guard !Task.isCancelled, pendingImportURL == url else { return }
                importedData = data
                importFilePassword = ""
                pendingImportURL = nil
                showingImportPasswordAlert = true
            } catch {
                guard !Task.isCancelled, pendingImportURL == url else { return }
                pendingImportURL = nil
                showAlert(title: "Import Error", message: error.localizedDescription)
            }
        }
        .alert("Decrypt Backup", isPresented: $showingImportPasswordAlert) {
            SecureField("File Password", text: $importFilePassword)
            SwiftUI.Button("Decrypt") {
                performImportDecrypt()
            }
            SwiftUI.Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the password used to encrypt this backup file.")
        }
        .alert("Apple ID Password", isPresented: $showingApplePasswordAlert) {
            SecureField("Password", text: $applePasswordInput)
            SwiftUI.Button("Sign In") {
                performAppleSignIn()
            }
            SwiftUI.Button("Cancel", role: .cancel) {}
        } message: {
            if let email = importedAccount?.email {
                Text("Please enter Apple ID password for \(email) to complete sign-in.")
            } else {
                Text("Please enter your Apple ID password to complete sign-in.")
            }
        }
        .alert(alertTitle, isPresented: $showingMessageAlert) {
            SwiftUI.Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
        .sheet(isPresented: Binding<Bool>(
            get: { exportFileURL != nil },
            set: { if !$0 { exportFileURL = nil } }
        )) {
            if let url = exportFileURL {
                ActivityViewController(activityItems: [url])
            }
        }
    }
    
    private var divider: some View {
        Rectangle()
            .fill(Color.settingsDivider)
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }

    private func presentExportAlert() {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = windowScene.windows.first(where: { $0.isKeyWindow }),
              var top = window.rootViewController else { return }
        while let presented = top.presentedViewController {
            top = presented
        }
        
        let alert = UIAlertController(title: NSLocalizedString("Export Account", comment: ""), message: nil, preferredStyle: .alert)
        let alertVC = ExportAccountAlertViewController()
        alert.setValue(alertVC, forKey: "contentViewController")
        
        let exportAction = UIAlertAction(title: NSLocalizedString("Export", comment: ""), style: .default) { _ in
            let filePassword = alertVC.passwordTextField.text ?? ""
            let includeApplePassword = alertVC.isIncludePasswordChecked
            
            guard !filePassword.isEmpty else {
                showAlert(title: "Export Error", message: "File password cannot be empty.")
                return
            }
            
            do {
                let encryptedData = try ImportExport.exportAccount(password: filePassword, includeApplePassword: includeApplePassword)
                guard AuthManager.shared.currentAppleID != nil else { return }
                
                let tempDir = FileManager.default.temporaryDirectory
                let fileURL = tempDir.appendingPathComponent(AppConstants.accountConfigurationFileName)
                try encryptedData.write(to: fileURL)
                
                DispatchQueue.main.async {
                    self.exportFileURL = fileURL
                }
            } catch {
                showAlert(title: "Export Error", message: error.localizedDescription)
            }
        }
        
        let cancelAction = UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel)
        
        alert.addAction(exportAction)
        alert.addAction(cancelAction)
        
        top.present(alert, animated: true)
    }
    
    private func performImportDecrypt() {
        guard let data = importedData, !importFilePassword.isEmpty else { return }
        Task { @MainActor in
            do {
                let account = try await ImportExport.importAccount(data, filePassword: importFilePassword)
                self.importedAccount = account
                
                if let pass = account.password, !pass.isEmpty {
                    showAlert(title: "Account Imported", message: "Account \(account.email) imported successfully!")
                } else {
                    self.applePasswordInput = ""
                    self.showingApplePasswordAlert = true
                }
            } catch {
                showAlert(title: "Import Error", message: error.localizedDescription)
            }
        }
    }
    
    private func performAppleSignIn() {
        guard let account = importedAccount, !applePasswordInput.isEmpty else { return }
        AuthManager.shared.password = applePasswordInput
        showAlert(title: "Account Imported", message: "Account \(account.email) imported successfully!")
    }

    private func showAlert(title: String, message: String) {
        self.alertTitle = title
        self.alertMessage = message
        self.showingMessageAlert = true
    }
}

#if os(iOS)
private struct SourceURLDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(urls: [String]) {
        self.text = urls.joined(separator: "\n") + "\n"
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private struct SourceListExportView: View {
    @State private var urls: [String] = []
    @State private var selected: Set<String> = []
    @State private var skipped = 0
    @State private var loading = true
    @State private var showingExporter = false
    @State private var document: SourceURLDocument?
    @State private var errorMessage: String?
    @State private var didLoad = false

    var body: some View {
        List {
            Group {
            Section {
                Text("Save selected source URLs as a text file, one per line. This does not export account or pairing data. Review the list: even an ordinary URL path can contain a private feed key. Keep the exported file private.")
                if skipped > 0 {
                    Text("\(skipped) source(s) omitted because the URL is not plain HTTP(S) or contains login information, a query, or a fragment.")
                }
            }
            if loading {
                ProgressView("Reading saved sources…")
            } else if didLoad {
                if urls.isEmpty {
                    Text("No source URLs are available to export.")
                } else {
                    Section {
                        SwiftUI.Button(selected.count == urls.count ? "Deselect All" : "Select All") {
                            selected = selected.count == urls.count ? [] : Set(urls)
                        }
                        ForEach(urls, id: \.self) { url in
                            SwiftUI.Button {
                                if !selected.insert(url).inserted { selected.remove(url) }
                            } label: {
                                HStack {
                                    Image(systemName: selected.contains(url) ? "checkmark.circle.fill" : "circle")
                                    Text(verbatim: url).lineLimit(nil)
                                }
                            }
                            .accessibilityValue(selected.contains(url) ? Text("Selected") : Text("Not selected"))
                        }
                    }
                    SwiftUI.Button("Save \(selected.count) Selected URLs to Files") {
                        document = SourceURLDocument(urls: urls.filter { selected.contains($0) })
                        showingExporter = true
                    }
                    .disabled(selected.isEmpty)
                }
            } else {
                SwiftUI.Button("Retry") { Task { await loadSources() } }
            }
            }
            .listRowBackground(Color(uiColor: .themeCard))
        }
        .sideStoreListSurface()
        .navigationTitle("Export Source URLs")
        .task { if !didLoad { await loadSources() } }
        .fileExporter(isPresented: $showingExporter, document: document, contentType: .plainText,
                      defaultFilename: "SideStore-Sources") { result in
            document = nil
            if case let .failure(error) = result {
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != CocoaError.Code.userCancelled.rawValue {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .alert("Source Export", isPresented: Binding(get: { errorMessage != nil },
                                                      set: { if !$0 { errorMessage = nil } })) {
            SwiftUI.Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    @MainActor private func loadSources() async {
        loading = true
        defer { loading = false }
        let context = DatabaseManager.shared.persistentContainer.newBackgroundContext()
        do {
            let (list, omitted) = try await context.perform {
                let request = NSFetchRequest<Source>(entityName: "Source")
                request.fetchBatchSize = 32
                request.sortDescriptors = [NSSortDescriptor(keyPath: \Source.name, ascending: true),
                                           NSSortDescriptor(keyPath: \Source.identifier, ascending: true)]
                var unique = Set<String>()
                var ordered = [String]()
                var skipped = 0
                for source in try context.fetch(request) {
                    let url = source.sourceURL
                    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                          let scheme = c.scheme?.lowercased(), ["http", "https"].contains(scheme),
                          c.host?.isEmpty == false, c.user == nil, c.password == nil,
                          c.query == nil, c.fragment == nil else {
                        skipped += 1
                        continue
                    }
                    if unique.insert(url.absoluteString).inserted { ordered.append(url.absoluteString) }
                }
                return (ordered, skipped)
            }
            guard !Task.isCancelled else { return }
            urls = list
            skipped = omitted
            didLoad = true
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}
#endif

#if !os(tvOS)
struct DocumentPickerView: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL?) -> Void
    
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.delegate = context.coordinator
        return picker
    }
    
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    
    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }
    
    class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL?) -> Void
        init(onPick: @escaping (URL?) -> Void) {
            self.onPick = onPick
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onPick(nil)
        }
    }
}
#else
struct DocumentPickerView: UIViewControllerRepresentable {
    let contentTypes: [UTType]
    let onPick: (URL?) -> Void
    
    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        DispatchQueue.main.async {
            TVWebFileTransferManager.shared.startImport(
                contentTypes: contentTypes,
                title: "Import File",
                presentingVC: vc
            ) { url in
                onPick(url)
            }
        }
        return vc
    }
    
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
#endif

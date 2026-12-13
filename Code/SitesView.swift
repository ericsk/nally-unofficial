import SwiftUI
import SwiftData
import os

private let sitesLogger = Logger(subsystem: "org.yllan.Nally", category: "SitesView")

struct SitesView: View {
    @Bindable var controller: YLController
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \YLSite.name) private var sites: [YLSite]

    @State private var selectedSite: YLSite?
    @State private var searchText: String = ""
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var saveErrorMessage: String?
    @State private var deletedSiteIDs: Set<UUID> = []

    var onConnect: (YLSite) -> Void

    private var filteredSites: [YLSite] {
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            return sites
        }
        let query = trimmed.lowercased()
        return sites.filter {
            $0.name.lowercased().contains(query) || $0.address.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let storageError = controller.storageErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                    Text(storageError)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.yellow.opacity(0.15))
                Divider()
            }

            NavigationSplitView(columnVisibility: $columnVisibility) {
                VStack(spacing: 0) {
                    if filteredSites.isEmpty && !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        ContentUnavailableView.search(text: searchText)
                    } else {
                        List(selection: $selectedSite) {
                            ForEach(filteredSites) { site in
                                HStack(spacing: 8) {
                                    Image(systemName: isSSH(site) ? "lock.shield.fill" : "network")
                                        .font(.callout)
                                        .foregroundStyle(isSSH(site) ? .blue : .teal)
                                        .accessibilityHidden(true)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(site.name.isEmpty ? "Untitled Site" : site.name)
                                            .font(.body.weight(.medium))
                                            .lineLimit(1)
                                        Text(site.address.isEmpty ? "(address)" : site.address)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    ProtocolBadge(isSSH: isSSH(site))
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                                .simultaneousGesture(
                                    TapGesture(count: 2).onEnded {
                                        onConnect(site)
                                    }
                                )
                                .contextMenu {
                                    Button {
                                        onConnect(site)
                                    } label: {
                                        Label("Connect", systemImage: "bolt.fill")
                                    }

                                    Button {
                                        selectedSite = site
                                        duplicateSelectedSite()
                                    } label: {
                                        Label("Duplicate", systemImage: "doc.on.doc")
                                    }

                                    Divider()

                                    Button(role: .destructive) {
                                        deleteSite(site)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                                .tag(site)
                            }
                        }
                        .listStyle(.sidebar)
                    }

                    Divider()

                    HStack(spacing: 0) {
                        Button(action: addSite) {
                            Image(systemName: "plus")
                                .font(.caption.weight(.medium))
                                .frame(width: 28, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.primary)
                        .help("Add new site")
                        .accessibilityLabel("Add Site")

                        Divider()
                            .frame(height: 12)

                        Button(action: deleteSelectedSite) {
                            Image(systemName: "minus")
                                .font(.caption.weight(.medium))
                                .frame(width: 28, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selectedSite == nil ? .tertiary : .primary)
                        .disabled(selectedSite == nil)
                        .help("Remove selected site")
                        .accessibilityLabel("Remove Selected Site")

                        Divider()
                            .frame(height: 12)

                        Button(action: duplicateSelectedSite) {
                            Image(systemName: "doc.on.doc")
                                .font(.caption.weight(.medium))
                                .frame(width: 28, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(selectedSite == nil ? .tertiary : .primary)
                        .disabled(selectedSite == nil)
                        .help("Duplicate selected site")
                        .accessibilityLabel("Duplicate Selected Site")

                        Spacer()
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
                .searchable(text: $searchText, placement: .sidebar, prompt: "Search sites...")
                .navigationTitle("Bookmarks")
            } detail: {
                if let site = selectedSite {
                    let siteID = site.id
                    SiteDetailView(
                        site: site,
                        isSaveSuppressed: { deletedSiteIDs.contains(siteID) },
                        onConnect: onConnect,
                        onSave: { savedSite, oldAddress, oldAccount in
                            saveSiteChanges(savedSite, oldAddress: oldAddress, oldAccount: oldAccount)
                        }
                    )
                    .id(siteID)
                } else {
                    ContentUnavailableView(
                        "No Site Selected",
                        systemImage: "bookmark.circle",
                        description: Text("Select a site from the sidebar to view or edit details, or double-click a site to connect.")
                    )
                }
            }
        }
        .frame(minWidth: 620, minHeight: 440)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    persistModelContext()
                    controller.refreshSitesList()
                    dismiss()
                }
            }
        }
        .alert(
            "Unable to Save Bookmarks",
            isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                saveErrorMessage = nil
            }
        } message: {
            Text(saveErrorMessage ?? "")
        }
        .onAppear {
            if selectedSite == nil && !sites.isEmpty {
                selectedSite = sites.first
            }
        }
    }

    private func isSSH(_ site: YLSite) -> Bool {
        return site.address.lowercased().hasPrefix("ssh://")
    }

    private func persistModelContext() {
        do {
            try modelContext.save()
        } catch {
            sitesLogger.error("Failed to save SwiftData modelContext: \(error.localizedDescription, privacy: .public)")
            saveErrorMessage = error.localizedDescription
        }
    }

    private func addSite() {
        let newSite = YLSite(name: "New Site", address: "bbs.example.com")
        modelContext.insert(newSite)
        persistModelContext()
        controller.refreshSitesList()
        selectedSite = newSite
    }

    private func deleteSelectedSite() {
        guard let site = selectedSite else { return }
        deleteSite(site)
    }

    private func deleteSite(_ site: YLSite) {
        let siteID = site.id
        let address = site.address
        let account = site.account
        deletedSiteIDs.insert(siteID)
        if selectedSite?.id == siteID {
            selectedSite = nil
        }
        modelContext.delete(site)
        persistModelContext()
        controller.deleteKeychainCredentials(address: address, account: account)
        controller.refreshSitesList()
    }

    private func duplicateSelectedSite() {
        guard let site = selectedSite else { return }
        let dup = site.copySite()
        dup.name = "\(site.name) Copy"
        modelContext.insert(dup)
        selectedSite = dup
        persistModelContext()
        if !dup.address.isEmpty && !dup.account.isEmpty && !dup.password.isEmpty {
            controller.updateKeychainCredentials(
                oldAddress: "",
                oldAccount: "",
                newAddress: dup.address,
                newAccount: dup.account,
                newPassword: dup.password
            )
        }
        controller.refreshSitesList()
    }

    private func saveSiteChanges(_ targetSite: YLSite, oldAddress: String, oldAccount: String) {
        guard !targetSite.isDeleted,
              targetSite.modelContext != nil,
              !deletedSiteIDs.contains(targetSite.id) else {
            return
        }
        persistModelContext()
        controller.saveSiteCredentials(for: targetSite, oldAddress: oldAddress, oldAccount: oldAccount)
        controller.refreshSitesList()
    }
}

struct ProtocolBadge: View {
    let isSSH: Bool

    var body: some View {
        Text(isSSH ? "SSH" : "TELNET")
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(isSSH ? Color.blue.opacity(0.15) : Color.teal.opacity(0.15))
            .foregroundStyle(isSSH ? .blue : .teal)
            .clipShape(Capsule())
    }
}

struct SiteDetailView: View {
    @Bindable var site: YLSite
    var isSaveSuppressed: () -> Bool
    var onConnect: (YLSite) -> Void
    var onSave: (YLSite, String, String) -> Void

    @State private var savedAddress: String
    @State private var savedAccount: String

    init(
        site: YLSite,
        isSaveSuppressed: @escaping () -> Bool = { false },
        onConnect: @escaping (YLSite) -> Void,
        onSave: @escaping (YLSite, String, String) -> Void
    ) {
        self.site = site
        self.isSaveSuppressed = isSaveSuppressed
        self.onConnect = onConnect
        self.onSave = onSave
        self._savedAddress = State(initialValue: site.address)
        self._savedAccount = State(initialValue: site.account)
    }

    static func canCommitSave(for site: YLSite, isSuppressed: Bool) -> Bool {
        !isSuppressed && !site.isDeleted && site.modelContext != nil
    }

    private func commitSave() {
        guard Self.canCommitSave(for: site, isSuppressed: isSaveSuppressed()) else { return }
        let oldAddr = savedAddress
        let oldAcct = savedAccount
        savedAddress = site.address
        savedAccount = site.account
        onSave(site, oldAddr, oldAcct)
    }

    var body: some View {
        Form {
            Section(header: Label("Site Identification", systemImage: "globe")) {
                TextField("Name:", text: $site.name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitSave() }
                TextField("Address:", text: $site.address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitSave() }
            }

            Section(header: Label("Credentials (Optional Auto-login)", systemImage: "key.fill")) {
                TextField("Account:", text: $site.account)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitSave() }
                SecureField("Password:", text: $site.password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitSave() }
            }

            Section(header: Label("Connection Parameters", systemImage: "slider.horizontal.3")) {
                Picker("Encoding:", selection: $site.encoding) {
                    Text("Big5 (Taiwan)").tag(YLEncoding.YLBig5Encoding)
                    Text("GBK (China)").tag(YLEncoding.YLGBKEncoding)
                    Text("UTF-8 (Unicode)").tag(YLEncoding.YLUTF8Encoding)
                }

                Picker("ANSI Color Key:", selection: $site.ansiColorKey) {
                    Text("Ctrl-U").tag(YLANSIColorKey.YLCtrlUANSIColorKey)
                    Text("Esc + Esc").tag(YLANSIColorKey.YLEscEscEscANSIColorKey)
                }

                Toggle("Detect Double-Byte Characters", isOn: $site.detectDoubleByte)
            }

            Section {
                Button {
                    commitSave()
                    onConnect(site)
                } label: {
                    HStack {
                        Spacer()
                        Label("Connect Now", systemImage: "bolt.fill")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(.blue)
            }
        }
        .formStyle(.grouped)
        .onChange(of: site.encoding) { _, _ in commitSave() }
        .onChange(of: site.ansiColorKey) { _, _ in commitSave() }
        .onChange(of: site.detectDoubleByte) { _, _ in commitSave() }
        .onDisappear { commitSave() }
    }
}

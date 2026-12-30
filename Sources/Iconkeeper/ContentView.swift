import AppKit
import SwiftUI
import UniformTypeIdentifiers
import IconkeeperKit

private enum AppFilter: String {
    case all, custom, original

    var emptyDescription: String {
        switch self {
        case .all: ""
        case .custom: "No apps have a custom icon."
        case .original: "No apps are using their original icon."
        }
    }
}

private enum AppSort: String {
    case name, customFirst, recentlyChanged
}

private struct PendingExport: Identifiable {
    let app: AppRecord
    let format: IconExportFormat
    var id: String { "\(app.path)|\(format.rawValue)" }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false
    @State private var showBrowse = false
    @State private var showSaveProfile = false
    @State private var applyProfileName: String?
    @State private var deleteProfileName: String?
    @State private var overwriteProfileName: String?
    @State private var overwriteImportURL: URL?
    @State private var overwriteImportName: String?
    @State private var pendingExport: PendingExport?
    @State private var newProfileName = ""
    @FocusState private var newProfileFocused
    @SceneStorage("selectionPath") private var savedSelection: String?
    @AppStorage("sidebarAppFilter") private var appFilterRaw = AppFilter.all.rawValue
    @AppStorage("sidebarAppSort") private var appSortRaw = AppSort.name.rawValue

    private var filterOption: AppFilter { AppFilter(rawValue: appFilterRaw) ?? .all }
    private var sortOption: AppSort { AppSort(rawValue: appSortRaw) ?? .name }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task {
            model.startIfNeeded()
            model.refreshHelperStatus()
        }
        .alert("Install Iconkeeper Helper?", isPresented: Binding(get: { model.showHelperPrompt }, set: { model.showHelperPrompt = $0 })) {
            Button("Install Helper") { model.dismissHelperPrompt(install: true) }
            Button("Not Now", role: .cancel) { model.dismissHelperPrompt(install: false) }
        } message: {
            Text("The helper reapplies your custom icons after apps update, without Iconkeeper open. You can install or remove it anytime from the Iconkeeper menu.")
        }
        .onChange(of: model.chooseRequest) { _, _ in
            if let app = model.selectedApp { chooseIcon(for: app) }
        }
        .onChange(of: model.browseRequest) { _, _ in showBrowse = true }
        .onChange(of: model.exportRequest) { _, format in
            guard let format else { return }
            model.exportRequest = nil
            if let app = model.selectedApp { exportIcon(for: app, format: format) }
        }
        .onAppear {
            if let savedSelection, model.selectionPath == nil, visibleApps.contains(where: { $0.path == savedSelection }) {
                model.selectionPath = savedSelection
            }
            if model.selectionPath == nil { model.selectionPath = visibleApps.first?.path }
        }
        .onChange(of: model.selectionPath) { _, new in savedSelection = new }
        .onChange(of: visibleApps) { _, apps in
            if model.selectionPath == nil || !apps.contains(where: { $0.path == model.selectionPath }) {
                model.selectionPath = apps.first?.path
            }
        }
        .alert("Unable to Change Icon", isPresented: errorBinding) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $showSaveProfile) { saveProfileSheet }
        .confirmationDialog(
            "Restore Original Icon?",
            isPresented: Binding(get: { model.restoreChoiceApp != nil }, set: { if !$0 { model.restoreChoiceApp = nil } })
        ) {
            Button("Restore Light Icon") {
                if let app = model.restoreChoiceApp { model.restoreLightIcon(for: app) }
                model.restoreChoiceApp = nil
            }
            Button("Restore Dark Icon") {
                if let app = model.restoreChoiceApp { model.removeDarkIcon(for: app) }
                model.restoreChoiceApp = nil
            }
            Button("Restore Both", role: .destructive) {
                if let app = model.restoreChoiceApp { model.restoreOriginalIcon(app: app) }
                model.restoreChoiceApp = nil
            }
            Button("Cancel", role: .cancel) { model.restoreChoiceApp = nil }
        } message: {
            Text("This app has both a custom light and dark icon. Choose which ones to restore to the original.")
        }
        .confirmationDialog(
            "Export Icon?",
            isPresented: Binding(get: { pendingExport != nil }, set: { if !$0 { pendingExport = nil } }),
            titleVisibility: .visible,
            presenting: pendingExport
        ) { request in
            Button("Export Light Icon") {
                pendingExport = nil
                exportSingle(for: request.app, format: request.format, appearance: .light, namedForVariant: true)
            }
            Button("Export Dark Icon") {
                pendingExport = nil
                exportSingle(for: request.app, format: request.format, appearance: .dark, namedForVariant: true)
            }
            Button("Export Both Icons…") {
                pendingExport = nil
                exportBoth(for: request.app, format: request.format)
            }
            Button("Cancel", role: .cancel) { pendingExport = nil }
        } message: { _ in
            Text("This app has both a light and dark icon. Choose which to export.")
        }
        .confirmationDialog(
            "Apply Profile?",
            isPresented: Binding(get: { applyProfileName != nil }, set: { if !$0 { applyProfileName = nil } })
        ) {
            Button("Apply Profile") {
                if let name = applyProfileName { model.applyProfile(name: name) }
                applyProfileName = nil
            }
            Button("Cancel", role: .cancel) { applyProfileName = nil }
        } message: {
            Text("Applying replaces your current custom icons, restoring originals for apps not in the profile \(applyProfileName ?? "").")
        }
        .confirmationDialog(
            "Delete Profile?",
            isPresented: Binding(get: { deleteProfileName != nil }, set: { if !$0 { deleteProfileName = nil } })
        ) {
            Button("Delete Profile", role: .destructive) {
                if let name = deleteProfileName { model.deleteProfile(name: name) }
                deleteProfileName = nil
            }
            Button("Cancel", role: .cancel) { deleteProfileName = nil }
        } message: {
            Text("Delete saved profile \(deleteProfileName ?? "")? Current icons stay unchanged.")
        }
        .confirmationDialog(
            "Replace Existing Profile?",
            isPresented: Binding(get: { overwriteProfileName != nil }, set: { if !$0 { overwriteProfileName = nil } })
        ) {
            Button("Replace Profile", role: .destructive) {
                if let name = overwriteProfileName { performSaveProfile(name) }
                overwriteProfileName = nil
            }
            Button("Cancel", role: .cancel) { overwriteProfileName = nil }
        } message: {
            Text("A profile named \(overwriteProfileName ?? "") already exists. Replace its saved icons?")
        }
        .confirmationDialog(
            "Replace Existing Profile?",
            isPresented: Binding(get: { overwriteImportName != nil }, set: { if !$0 { overwriteImportName = nil; overwriteImportURL = nil } })
        ) {
            Button("Replace Profile", role: .destructive) {
                if let url = overwriteImportURL {
                    model.importProfile(from: url, replacingExisting: true)
                }
                overwriteImportName = nil
                overwriteImportURL = nil
            }
            Button("Cancel", role: .cancel) { overwriteImportName = nil; overwriteImportURL = nil }
        } message: {
            Text("A profile named \(overwriteImportName ?? "") already exists. Replace its saved icons with the imported backup?")
        }
    }

    private var saveProfileSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Current Icons as Profile").font(.headline)
            Text("Saves the current custom icon for every app. Applying a profile restores originals for apps not in the profile, then applies profile icons.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Profile name", text: $newProfileName)
                .focused($newProfileFocused)
                .onSubmit { saveProfile() }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showSaveProfile = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { saveProfile() }
                    .disabled(newProfileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { newProfileFocused = true }
    }

    private func saveProfile() {
        let name = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if model.profiles.contains(name) {
            overwriteProfileName = name
            return
        }
        performSaveProfile(name)
    }

    private func performSaveProfile(_ name: String) {
        model.saveProfile(name: name)
        showSaveProfile = false
        newProfileName = ""
    }

    private var visibleApps: [AppRecord] {
        _ = model.iconRevision
        let base = model.filteredApps
        guard filterOption != .all || sortOption != .name else { return base }
        let dates = model.store.storedIconModificationDates()
        let filtered: [AppRecord]
        switch filterOption {
        case .all:
            filtered = base
        case .custom:
            filtered = base.filter { dates[$0.bundleIdentifier] != nil }
        case .original:
            filtered = base.filter { dates[$0.bundleIdentifier] == nil }
        }
        switch sortOption {
        case .name:
            return filtered
        case .customFirst:
            return filtered.sorted { lhs, rhs in
                let lCustom = dates[lhs.bundleIdentifier] != nil
                let rCustom = dates[rhs.bundleIdentifier] != nil
                if lCustom != rCustom { return lCustom }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        case .recentlyChanged:
            return filtered.sorted { lhs, rhs in
                let lDate = dates[lhs.bundleIdentifier]
                let rDate = dates[rhs.bundleIdentifier]
                switch (lDate, rDate) {
                case let (l?, r?) where l != r: return l > r
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private var sidebar: some View {
        @Bindable var model = model
        let apps = visibleApps
        return VStack(spacing: 8) {
            List(apps, selection: $model.selectionPath) { app in
            HStack(spacing: 8) {
                Image(nsImage: appIconImage(for: app))
                    .resizable().scaledToFit().frame(width: 24, height: 24)
                Text(app.name).lineLimit(1)
                Spacer()
                if model.store.hasCustomIcon(for: app.bundleIdentifier)
                    || model.store.hasDarkIcon(for: app.bundleIdentifier) {
                    Text("Custom").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 40)
            .tag(app.path)
            .contextMenu {
                Button("Select Custom Icon…") { select(app); model.requestChoose() }
                Button("Browse macOSIcons…") { select(app); model.requestBrowse() }
                Menu("Export Icon As") { exportButtons(for: app) }
                Button("Restore Original Icon") { select(app); model.requestRestoreOriginalIcon(app: app) }
                    .disabled(!model.store.hasCustomIcon(for: app.bundleIdentifier)
                              && !model.store.hasDarkIcon(for: app.bundleIdentifier))
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Search apps")
        HStack(spacing: 8) {
            Menu {
                menuChoice("All Apps", selected: filterOption == .all) { appFilterRaw = AppFilter.all.rawValue }
                menuChoice("Custom Icons", selected: filterOption == .custom) { appFilterRaw = AppFilter.custom.rawValue }
                menuChoice("Original Icons", selected: filterOption == .original) { appFilterRaw = AppFilter.original.rawValue }
            } label: {
                Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.borderlessButton)
            Menu {
                menuChoice("Name", selected: sortOption == .name) { appSortRaw = AppSort.name.rawValue }
                menuChoice("Custom First", selected: sortOption == .customFirst) { appSortRaw = AppSort.customFirst.rawValue }
                menuChoice("Recently Changed", selected: sortOption == .recentlyChanged) { appSortRaw = AppSort.recentlyChanged.rawValue }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .menuStyle(.borderlessButton)
            Menu {
                Button("Save Current as Profile…") { showSaveProfile = true }
                Button("Import Profile…") { chooseProfileToImport() }
                if model.profiles.isEmpty {
                    Button("No profiles saved") {}.disabled(true)
                } else {
                    Divider()
                    ForEach(model.profiles, id: \.self) { name in
                        Menu(name) {
                            Button("Apply Profile") { applyProfileName = name }
                            Button("Export Profile…") { exportProfile(name) }
                            Button("Delete Profile", role: .destructive) { deleteProfileName = name }
                        }
                    }
                }
            } label: {
                Label("Profiles", systemImage: "person.crop.square.stack")
            }
            .menuStyle(.borderlessButton)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        .safeAreaInset(edge: .bottom) {
            Text("\(apps.count) apps")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 4)
        }
        .overlay {
            if apps.isEmpty {
                if model.scanner.isLoading {
                    ContentUnavailableView {
                        Label("Loading Apps…", systemImage: "hourglass")
                    } description: {
                        Text("Scanning Applications and system app folders.")
                    } actions: {
                        ProgressView()
                    }
                } else if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView(
                        "No Results",
                        systemImage: "magnifyingglass",
                        description: Text("No apps match \"\(model.searchText)\".")
                    )
                } else if filterOption != .all {
                    ContentUnavailableView(
                        "No Matching Apps",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(filterOption.emptyDescription)
                    )
                } else {
                    ContentUnavailableView(
                        "No Apps",
                        systemImage: "app.badge",
                        description: Text("Iconkeeper only looks in the Applications folder and system app folders. This list may be empty while Spotlight is indexing.")
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func menuChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func select(_ app: AppRecord) {
        model.selectionPath = app.path
    }



    @ViewBuilder
    private var detail: some View {
        if let app = model.selectedApp {
            let hasCustom = model.store.hasCustomIcon(for: app.bundleIdentifier)
            let hasDark = model.store.hasDarkIcon(for: app.bundleIdentifier)
            let hasAnyCustom = hasCustom || hasDark
            let lightHistory = model.historyEntries(for: app, appearance: .light)
            let darkHistory = model.historyEntries(for: app, appearance: .dark)
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(app.name).font(.title2)
                if hasDark {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            previewColumn(app: app, appearance: .light, title: "Light", boxSize: 280, iconSize: 220,
                                          largeSize: 180, midSize: 92)
                            previewColumn(app: app, appearance: .dark, title: "Dark", boxSize: 280, iconSize: 220,
                                          largeSize: 180, midSize: 92)
                            actionPanel(app: app, hasAnyCustom: hasAnyCustom, hasDark: hasDark,
                                        buttonMinWidth: 160, showStrip: false)
                                .frame(width: 360)
                        }
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .top, spacing: 14) {
                                previewColumnBelow(app: app, appearance: .light, title: "Light", boxSize: 280, iconSize: 220)
                                previewColumnBelow(app: app, appearance: .dark, title: "Dark", boxSize: 280, iconSize: 220)
                            }
                            actionPanel(app: app, hasAnyCustom: hasAnyCustom, hasDark: hasDark,
                                        buttonMinWidth: 180, showStrip: false)
                        }
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) {
                            previewBox(app: app, boxSize: 380, iconSize: 300, appearance: .light)
                            actionPanel(app: app, hasAnyCustom: hasAnyCustom, hasDark: hasDark, buttonMinWidth: 160)
                                .frame(width: 360)
                        }
                        HStack(alignment: .top, spacing: 16) {
                            previewBox(app: app, boxSize: 280, iconSize: 220, appearance: .light)
                            actionPanel(app: app, hasAnyCustom: hasAnyCustom, hasDark: hasDark, buttonMinWidth: 300)
                                .frame(width: 300)
                        }
                    }
                }
                if !lightHistory.isEmpty || !darkHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recent Icons").font(.subheadline).foregroundStyle(.secondary)
                        if !lightHistory.isEmpty {
                            historyRow(title: "Light", entries: lightHistory, app: app, appearance: .light)
                        }
                        if !darkHistory.isEmpty {
                            historyRow(title: "Dark", entries: darkHistory, app: app, appearance: .dark)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(20)
            .background(dropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                loadDroppedItem(providers, app: app)
                return true
            }
            .sheet(isPresented: $showBrowse) {
                BrowseIconsView(app: app)
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { chooseIcon(for: app) } label: { Label("Select Custom Icon", systemImage: "photo") }
                        .help("Choose a custom icon file (⌘O)")
                    Button { showBrowse = true } label: { Label("Browse macOSIcons", systemImage: "magnifyingglass") }
                        .help("Browse macosicons.com icons (⌘B)")
                    Button { model.requestRestoreOriginalIcon(app: app) } label: { Label("Restore Original Icon", systemImage: "arrow.uturn.backward") }
                        .help("Remove custom icon (⇧⌘R)")
                        .disabled(!hasAnyCustom)
                    Menu { exportButtons(for: app) } label: { Label("Export Icon", systemImage: "square.and.arrow.up") }
                        .help("Export the current icon")
                }
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "sidebar.right")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func previewColumn(app: AppRecord, appearance: IconAppearance, title: String,
                               boxSize: CGFloat, iconSize: CGFloat,
                               largeSize: CGFloat, midSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            HStack(alignment: .center, spacing: 12) {
                previewBox(app: app, boxSize: boxSize, iconSize: iconSize, appearance: appearance)
                VStack(alignment: .center, spacing: 8) {
                    iconView(app: app, size: largeSize, appearance: appearance)
                    iconView(app: app, size: midSize, appearance: appearance)
                    HStack(alignment: .bottom, spacing: 8) {
                        iconView(app: app, size: 24, appearance: appearance)
                        iconView(app: app, size: 16, appearance: appearance)
                    }
                }
            }
        }
    }

    private func previewColumnBelow(app: AppRecord, appearance: IconAppearance, title: String,
                                    boxSize: CGFloat, iconSize: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: boxSize, alignment: .leading)
            previewBox(app: app, boxSize: boxSize, iconSize: iconSize, appearance: appearance)
            iconView(app: app, size: 160, appearance: appearance)
            iconView(app: app, size: 80, appearance: appearance)
            HStack(alignment: .bottom, spacing: 8) {
                iconView(app: app, size: 24, appearance: appearance)
                iconView(app: app, size: 16, appearance: appearance)
            }
        }
    }

    private func historyRow(title: String, entries: [IconHistoryEntry], app: AppRecord,
                            appearance: IconAppearance) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).frame(width: 34, alignment: .leading)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(entries) { entry in
                        historyButton(entry, for: app, appearance: appearance)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func historyButton(_ entry: IconHistoryEntry, for app: AppRecord,
                               appearance: IconAppearance) -> some View {
        Button {
            model.reapplyHistoryIcon(entry, for: app, appearance: appearance)
        } label: {
            Group {
                if let image = NSImage(contentsOf: entry.url) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo")
                }
            }
            .frame(width: 44, height: 44)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .help("Apply this \(appearance == .dark ? "dark" : "light") icon")
        .contextMenu {
            Button("Apply to Light Icon") { model.reapplyHistoryIcon(entry, for: app, appearance: .light) }
            Button("Apply to Dark Icon") { model.reapplyHistoryIcon(entry, for: app, appearance: .dark) }
            Divider()
            Menu("Export Icon As") { historyExportButtons(for: app, entry: entry, appearance: appearance) }
        }
    }

    @ViewBuilder
    private func historyExportButtons(for app: AppRecord, entry: IconHistoryEntry,
                                      appearance: IconAppearance) -> some View {
        ForEach(IconExportFormat.allCases) { format in
            Button("\(format.displayName) (.\(format.fileExtension))…") {
                exportHistoryIcon(entry, for: app, appearance: appearance, format: format)
            }
        }
    }

    private func exportHistoryIcon(_ entry: IconHistoryEntry, for app: AppRecord,
                                   appearance: IconAppearance, format: IconExportFormat) {
        let panel = NSSavePanel()
        panel.title = "Export \(appearance == .dark ? "Dark" : "Light") Icon for \(app.name)"
        let suffix = appearance == .dark ? " Dark" : " Light"
        panel.nameFieldStringValue = "\(app.name)\(suffix).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.exportHistoryIcon(entry, format: format, to: url)
        }
    }

    private func sizeStrip(app: AppRecord, appearance: IconAppearance) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            iconView(app: app, size: 180, appearance: appearance)
            VStack(alignment: .leading, spacing: 16) {
                iconView(app: app, size: 92, appearance: appearance)
                HStack(alignment: .bottom, spacing: 12) {
                    iconView(app: app, size: 24, appearance: appearance)
                    iconView(app: app, size: 16, appearance: appearance)
                }
            }
        }
    }

    private func actionPanel(app: AppRecord, hasAnyCustom: Bool, hasDark: Bool,
                             buttonMinWidth: CGFloat, showStrip: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if showStrip {
                sizeStrip(app: app, appearance: .light)
                Divider()
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: buttonMinWidth), spacing: 10)],
                alignment: .leading,
                spacing: 10
            ) {
                Button("Select Custom Icon…") { chooseIcon(for: app) }
                    .help("Choose a custom icon file (⌘O)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Browse macOSIcons…") { showBrowse = true }
                    .help("Browse macosicons.com icons (⌘B)")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Select Dark Mode Icon…") { chooseDarkIcon(for: app) }
                    .help("Choose an icon shown when macOS uses dark mode")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Restore Original Icon") { model.requestRestoreOriginalIcon(app: app) }
                    .help("Remove custom icon (⇧⌘R)")
                    .disabled(!hasAnyCustom)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Menu("Export Icon…") { exportButtons(for: app) }
                    .help("Export the current icon in another format")
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasAnyCustom, IconApplier.isSealedSystemApp(app.path) {
                    Button("Create Dock Wrapper…") { model.createWrapper(for: app) }
                        .help("Sealed system apps cannot take a custom icon. This creates a wrapper app with a custom icon that opens the real app — pin it to the Dock in place of the system tile.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if hasAnyCustom {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Dark Mode Icon").font(.subheadline.weight(.medium))
                    Text(hasDark ? "Shown when macOS uses dark mode" : "Uses the light icon")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Remove Dark Mode Icon") { model.removeDarkIcon(for: app) }
                        .disabled(!hasDark)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
        }
    }

    private func previewBox(app: AppRecord, boxSize: CGFloat, iconSize: CGFloat,
                            appearance: IconAppearance) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.4))
            iconView(app: app, size: iconSize, appearance: appearance)
        }
        .frame(width: boxSize, height: boxSize)
        .background(dropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
        .contextMenu {
            Button("Select Custom Icon…") { chooseIcon(for: app) }
            Button("Browse macOSIcons…") { showBrowse = true }
            Button("Select Dark Mode Icon…") { chooseDarkIcon(for: app) }
            Menu("Export Icon As") { exportButtons(for: app) }
            Button("Restore Original Icon") { model.requestRestoreOriginalIcon(app: app) }
                .disabled(!model.store.hasCustomIcon(for: app.bundleIdentifier)
                          && !model.store.hasDarkIcon(for: app.bundleIdentifier))
        }
    }

    private func iconView(app: AppRecord, size: CGFloat, appearance: IconAppearance) -> some View {
        Image(nsImage: previewIconImage(for: app, appearance: appearance))
            .resizable().scaledToFit().frame(width: size, height: size)
    }

    /// Shows the stored image for the previewed variant so the light and dark
    /// icons can be inspected at every size regardless of the current macOS appearance.
    private func previewIconImage(for app: AppRecord, appearance: IconAppearance) -> NSImage {
        _ = model.iconRevision
        if model.store.hasIcon(for: app.bundleIdentifier, appearance: appearance),
           let image = NSImage(contentsOf: model.store.storedURL(for: app.bundleIdentifier, appearance: appearance)) {
            return image
        }
        if appearance == .dark,
           model.store.hasCustomIcon(for: app.bundleIdentifier),
           let image = NSImage(contentsOf: model.store.storedURL(for: app.bundleIdentifier)) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    /// NSWorkspace ignores IconServices overrides for sealed system apps, so
    /// show the stored icon file directly for those apps.
    private func appIconImage(for app: AppRecord) -> NSImage {
        _ = model.iconRevision
        let appearance = IconAppearance.current
        if IconApplier.isSealedSystemApp(app.path),
           model.store.hasIcon(for: app.bundleIdentifier, appearance: appearance),
           let image = NSImage(contentsOf: model.store.storedURL(for: app.bundleIdentifier, appearance: appearance)) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    @ViewBuilder
    private func exportButtons(for app: AppRecord) -> some View {
        ForEach(IconExportFormat.allCases) { format in
            Button("\(format.displayName) (.\(format.fileExtension))…") {
                exportIcon(for: app, format: format)
            }
        }
    }

    private func exportIcon(for app: AppRecord, format: IconExportFormat) {
        let hasLight = model.store.hasCustomIcon(for: app.bundleIdentifier)
        let hasDark = model.store.hasDarkIcon(for: app.bundleIdentifier)
        if hasLight && hasDark {
            pendingExport = PendingExport(app: app, format: format)
            return
        }
        let appearance: IconAppearance? = hasLight ? .light : (hasDark ? .dark : nil)
        exportSingle(for: app, format: format, appearance: appearance, namedForVariant: false)
    }

    private func exportSingle(for app: AppRecord, format: IconExportFormat,
                              appearance: IconAppearance?, namedForVariant: Bool) {
        let panel = NSSavePanel()
        panel.title = "Export Icon for \(app.name)"
        let suffix: String
        if namedForVariant {
            suffix = appearance == .dark ? " Dark" : " Light"
        } else {
            suffix = ""
        }
        panel.nameFieldStringValue = "\(app.name)\(suffix).\(format.fileExtension)"
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.exportIcon(for: app, appearance: appearance, format: format, to: url)
        }
    }

    private func exportBoth(for app: AppRecord, format: IconExportFormat) {
        let panel = NSOpenPanel()
        panel.title = "Export Both Icons for \(app.name)"
        panel.prompt = "Export"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let directory = panel.url {
            let lightURL = directory.appending(path: "\(app.name) Light.\(format.fileExtension)")
            let darkURL = directory.appending(path: "\(app.name) Dark.\(format.fileExtension)")
            model.exportIcon(for: app, appearance: .light, format: format, to: lightURL)
            model.exportIcon(for: app, appearance: .dark, format: format, to: darkURL)
        }
    }

    private func exportProfile(_ name: String) {
        let panel = NSSavePanel()
        panel.title = "Export Profile \(name)"
        panel.nameFieldStringValue = "\(name).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            model.exportProfile(name: name, to: url)
        }
    }

    private func chooseProfileToImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Profile"
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url,
              let name = model.profileNameForImport(from: url) else { return }
        if model.profiles.contains(name) {
            overwriteImportName = name
            overwriteImportURL = url
        } else {
            model.importProfile(from: url)
        }
    }

    private func chooseIcon(for app: AppRecord) {
        let panel = NSOpenPanel()
        panel.title = "Choose Icon for \(app.name)"
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "icon")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            model.applyIcon(at: url, to: app)
        }
    }

    private func chooseDarkIcon(for app: AppRecord) {
        let panel = NSOpenPanel()
        panel.title = "Choose Dark Mode Icon for \(app.name)"
        panel.allowedContentTypes = [.image, UTType(filenameExtension: "icon")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            model.applyDarkIcon(at: url, to: app)
        }
    }

    private func loadDroppedItem(_ providers: [NSItemProvider], app: AppRecord) {
        guard let provider = providers.first else { return }
        let model = self.model
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let urlValue = item as? URL { url = urlValue }
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            guard let url else {
                Task { @MainActor in model.errorMessage = "Could not read the dropped file as an icon." }
                return
            }
            Task { @MainActor in model.applyIcon(at: url, to: app) }
        }
    }
}
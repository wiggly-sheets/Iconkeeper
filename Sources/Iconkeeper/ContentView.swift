import AppKit
import SwiftUI
import UniformTypeIdentifiers
import IconkeeperKit

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .task { model.startIfNeeded() }
        .onChange(of: model.filteredApps) { _, apps in
            if model.selectionPath == nil { model.selectionPath = apps.first?.path }
        }
        .alert("Unable to Change Icon", isPresented: errorBinding) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    private var sidebar: some View {
        @Bindable var model = model
        return List(model.filteredApps, selection: $model.selectionPath) { app in
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                    .resizable().scaledToFit().frame(width: 24, height: 24)
                Text(app.name).lineLimit(1)
                Spacer()
                if model.store.hasCustomIcon(for: app.bundleIdentifier) {
                    Text("Custom").font(.caption).foregroundStyle(.secondary)
                }
            }
            .tag(app.path)
        }
        .navigationSplitViewColumnWidth(min: 240, ideal: 300)
        .searchable(text: $model.searchText, prompt: "Search apps")
        .overlay {
            if model.filteredApps.isEmpty {
                ContentUnavailableView(
                    "No Apps",
                    systemImage: "app.badge",
                    description: Text("Iconkeeper only looks in the Applications folder. This list may be empty while Spotlight is indexing.")
                )
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let app = model.selectedApp {
            let hasCustom = model.store.hasCustomIcon(for: app.bundleIdentifier)
            VStack(spacing: 16) {
                iconView(path: app.path, size: 128)
                Text(app.name).font(.title2)
                Text(app.bundleIdentifier).foregroundStyle(.secondary).textSelection(.enabled)
                Text(app.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 12) {
                    Button("Choose Icon…") { chooseIcon(for: app) }
                    Button("Restore Original") { model.restoreOriginalIcon(app: app) }
                        .disabled(!hasCustom)
                }
                Text(hasCustom ? "Custom icon stored. Helper reapplies it after app updates." : "Drop an icon file here, or choose one.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
            .background(dropTargeted ? Color.accentColor.opacity(0.12) : Color.clear)
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                loadDroppedItem(providers, app: app)
                return true
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "sidebar.right")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func iconView(path: String, size: CGFloat) -> some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable().scaledToFit().frame(width: size, height: size)
    }

    private func chooseIcon(for app: AppRecord) {
        let panel = NSOpenPanel()
        panel.title = "Choose Icon for \(app.name)"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            model.applyIcon(at: url, to: app)
        }
    }

    private func loadDroppedItem(_ providers: [NSItemProvider], app: AppRecord) {
        guard let provider = providers.first else { return }
        let model = self.model
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var url: URL?
            if let urlValue = item as? URL { url = urlValue }
            if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
            guard let url else { return }
            Task { @MainActor in model.applyIcon(at: url, to: app) }
        }
    }
}
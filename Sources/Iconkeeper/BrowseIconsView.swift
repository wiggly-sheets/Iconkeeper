import SwiftUI
import IconkeeperKit

struct BrowseIconsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let app: AppRecord

    @State private var query = ""
    @State private var hits: [MacOSIconsHit] = []
    @State private var loading = false
    @State private var searched = false
    @State private var applyingID: String?
    @State private var errorMessage: String?
    @State private var targetAppearance: IconAppearance = .light
    @FocusState private var searchFocused

    private var apiKey: String? { model.apiKeyStore.load() }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Icons for \(app.name)").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(applyingID != nil)
            }
            HStack(spacing: 8) {
                TextField("Search macosicons.com", text: $query)
                    .focused($searchFocused)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .disabled(apiKey == nil || loading)
                if loading { ProgressView() }
            }
            HStack(spacing: 8) {
                Text("Apply as:").font(.subheadline).foregroundStyle(.secondary)
                Picker("Apply as", selection: $targetAppearance) {
                    Text("Light Icon").tag(IconAppearance.light)
                    Text("Dark Icon").tag(IconAppearance.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(Color(nsColor: .systemRed))
            }
            content
        }
        .padding(16)
        .frame(minWidth: 640, idealWidth: 780)
        .task {
            searchFocused = true
            if query.isEmpty {
                query = app.name.replacingOccurrences(of: ".app", with: "")
            }
            await search()
        }
    }

    @ViewBuilder
    private var content: some View {
        if apiKey == nil {
            ContentUnavailableView(
                "API Key Needed",
                systemImage: "key",
                description: Text("Add your macosicons.com API key in Settings to browse icons.")
            )
            SettingsLink { Text("Open Settings") }
        } else if !loading && searched && hits.isEmpty {
            ContentUnavailableView(
                "No Icons Found",
                systemImage: "magnifyingglass",
                description: Text("No icons matched \"\(query)\".")
            )
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150))], spacing: 12) {
                    ForEach(hits) { hit in
                        Button { apply(hit) } label: {
                            VStack(spacing: 6) {
                                AsyncImage(url: URL(string: hit.lowResPngUrl)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().scaledToFit()
                                    case .failure:
                                        Image(systemName: "photo").resizable().scaledToFit()
                                            .foregroundStyle(.secondary)
                                    case .empty:
                                        ProgressView()
                                    @unknown default:
                                        ProgressView()
                                    }
                                }
                                .frame(height: 96)
                                Text(hit.appName).lineLimit(1)
                                if let creditUrl = hit.creditUrl, let url = URL(string: creditUrl) {
                                    Link("by \(hit.credit ?? "unknown") · macosicons.com", destination: url)
                                        .font(.caption).lineLimit(1)
                                } else {
                                    Text("by \(hit.credit ?? "unknown") · macosicons.com")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                if applyingID == hit.id { ProgressView() }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .disabled(applyingID != nil)
                    }
                }
            }
            .frame(maxHeight: 480)
        }
    }

    private func search() async {
        guard let apiKey else { return }
        loading = true
        errorMessage = nil
        defer { loading = false; searched = true }
        do {
            hits = try await MacOSIconsClient(apiKey: apiKey).search(query: query)
        } catch {
            errorMessage = error.localizedDescription
            hits = []
        }
    }

    private func apply(_ hit: MacOSIconsHit) {
        guard let apiKey else { return }
        applyingID = hit.id
        Task {
            defer { applyingID = nil }
            do {
                let url = try await MacOSIconsClient(apiKey: apiKey).downloadIcon(hit)
                defer { try? FileManager.default.removeItem(at: url) }
                switch targetAppearance {
                case .light: model.applyIcon(at: url, to: app)
                case .dark: model.applyDarkIcon(at: url, to: app)
                }
                if let message = model.errorMessage {
                    errorMessage = message
                    model.errorMessage = nil
                } else {
                    dismiss()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
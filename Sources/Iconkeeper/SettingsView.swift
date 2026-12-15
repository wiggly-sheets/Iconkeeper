import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section("macOSIcons.com") {
                SecureField("API key", text: $apiKey)
                HStack(spacing: 8) {
                    Button("Save") { save() }
                    Button("Remove") { remove() }
                        .disabled(apiKey.isEmpty && model.apiKeyStore.load() == nil)
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Link("Get an API key from macosicons.com",
                     destination: URL(string: "https://docs.macosicons.com/api-management")!)
                Text("Browse credits macosicons.com and the icon creator on every icon. Free keys: 50 queries/month, non-commercial use per site guidelines. Key stored in Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 8, for: .scrollContent)
        .frame(width: 520)
        .onAppear { apiKey = model.apiKeyStore.load() ?? "" }
    }

    private func save() {
        do {
            try model.apiKeyStore.save(apiKey)
            status = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Removed." : "Saved in Keychain."
        } catch {
            status = error.localizedDescription
        }
    }

    private func remove() {
        apiKey = ""
        do {
            try model.apiKeyStore.delete()
            status = "Removed."
        } catch {
            status = error.localizedDescription
        }
    }
}
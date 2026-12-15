import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section("macOSIcons.com") {
                SecureField("API key", text: $apiKey)
                    .onSubmit { save() }
                    .onChange(of: apiKey) { _, _ in save() }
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
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != (model.apiKeyStore.load() ?? "") else { return }
        do {
            try model.apiKeyStore.save(apiKey)
            status = trimmed.isEmpty ? "Removed — no key stored." : "Saved in Keychain."
        } catch {
            status = error.localizedDescription
        }
    }
}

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
            Section("Privileged Helper") {
                Text("One-time install lets Iconkeeper change icons on admin-owned apps (App Store and root-owned apps in /Applications) without a password prompt every time. Installs a root-owned helper in /usr/local/lib/iconkeeper plus a sudoers rule scoped to that helper script only.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.privilegedReady ? "Privileged helper: installed and verified." : "Privileged helper: not installed. Root-owned apps fall back to a password prompt per change.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Install Privileged Helper…") { model.installPrivilegedHelper() }
                    .disabled(model.privilegedReady)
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

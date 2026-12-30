import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var savedKey = ""
    @State private var status: String?

    var body: some View {
        Form {
            Section("macOSIcons.com") {
                SecureField("API key", text: $apiKey)
                    .onSubmit { save() }
                HStack {
                    Button("Save API Key") { save() }
                        .disabled(trimmedKey == savedKey)
                    if !savedKey.isEmpty {
                        Button("Remove Key", role: .destructive) {
                            apiKey = ""
                            save()
                        }
                    }
                }
                if let status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Link("Get an API key from macosicons.com",
                     destination: URL(string: "https://docs.macosicons.com/api-management")!)
                Text("Browse credits macosicons.com and the icon creator on every icon. Free keys: 50 queries/month, non-commercial use per site guidelines. Key stored in Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Icon Appearance") {
                Toggle("Adaptive artwork for Dark, Clear and Tinted modes (experimental)", isOn: Binding(
                    get: { model.adaptiveIconAppearance },
                    set: { model.adaptiveIconAppearance = $0 }
                ))
                Button("Reapply Custom Icons") { Task { _ = await model.reapplySealedIcons() } }
                Text("By default custom icons stay visible but unchanged in every icon appearance mode. Adaptive artwork derives darker, translucent and tinted versions for system apps using the IconServices override.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Note: The macOS Clear icon style may restyle custom icons in the Dock after the system renders them; Tinted keeps original artwork. This is a macOS limitation that Iconkeeper cannot override.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Icon History") {
                Toggle("Keep recent icons (last 5 per app)", isOn: Binding(
                    get: { model.iconHistoryEnabled },
                    set: { model.iconHistoryEnabled = $0 }
                ))
                Button("Clear Icon History", role: .destructive) { model.clearIconHistory() }
                    .disabled(!model.hasIconHistory)
                Text("When enabled, Iconkeeper keeps the last five icons applied to each app so you can reapply one from the Recent Icons row. Disable to stop saving new history without deleting existing entries.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Login Helper") {
                Text(loginHelperText)
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    if model.helperStatus == .enabled {
                        Button("Remove Login Helper…", role: .destructive) { model.removeHelper() }
                    } else {
                        Button("Install Login Helper…") { model.installHelper() }
                    }
                    if model.helperStatus == .requiresApproval {
                        Button("Open Login Items Settings…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
                Text("The login helper runs at sign-in and reapplies custom icons after apps update, without Iconkeeper open. Sealed system apps like Safari and Finder also need the Privileged Helper for automatic reapply. macOS may ask you to approve the login helper in System Settings > General > Login Items & Extensions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Privileged Helper") {
                Text("One-time install lets Iconkeeper change icons on admin-owned apps (App Store and root-owned apps in /Applications) without a password prompt every time. Installs a root-owned helper in /usr/local/lib/iconkeeper plus a sudoers rule scoped to that helper script only.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.privilegedReady ? "Privileged helper: installed and verified." : model.privilegedInstalled ? "Privileged helper: outdated. Update it to stop password prompts for system changes." : "Privileged helper: not installed. Root-owned apps fall back to a password prompt per change.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(model.privilegedInstalled ? "Update Privileged Helper…" : "Install Privileged Helper…") { model.installPrivilegedHelper() }
                        .disabled(model.privilegedReady)
                    if model.privilegedReady {
                        Button("Remove Privileged Helper…", role: .destructive) { model.removePrivilegedHelper() }
                    }
                }
            }
            Section("App Folders") {
                Text("Folders scanned for .app bundles directly inside them. /Applications and ~/Applications are always included.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.extraFolders, id: \.self) { folder in
                    HStack {
                        Text(folder)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(folder)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            model.removeExtraFolder(folder)
                        }
                    }
                }
                Button("Add Folder…") { chooseFolder() }
            }
        }
        .formStyle(.grouped)
        .contentMargins(.top, 8, for: .scrollContent)
        .frame(width: 520)
        .onAppear {
            apiKey = model.apiKeyStore.load() ?? ""
            savedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            model.refreshHelperStatus()
            model.refreshPrivileged()
        }
    }

    private var trimmedKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var loginHelperText: String {
        switch model.helperStatus {
        case .enabled: "Login helper: installed and running at sign-in."
        case .requiresApproval: "Login helper: registered, waiting for approval in System Settings."
        case .notRegistered: "Login helper: not installed."
        case .notFound: "Login helper: not installed."
        @unknown default: "Login helper status unknown."
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            model.addExtraFolders(panel.urls.map(\.path))
        }
    }

    private func save() {
        let trimmed = trimmedKey
        guard trimmed != savedKey else { return }
        do {
            try model.apiKeyStore.save(trimmed)
            savedKey = trimmed
            status = trimmed.isEmpty ? "Removed — no key stored." : "Saved in Keychain."
        } catch {
            status = error.localizedDescription
        }
    }
}

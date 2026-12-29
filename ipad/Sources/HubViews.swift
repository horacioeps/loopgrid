import LoopGridRemote
import SwiftUI
import UIKit

/// Standalone mode, connection screen: the VPS HUB as another source, next to the Mac.
struct HubSection: View {
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Internet hub (\(HubConfig.host))").font(.lg(.headline)).foregroundColor(PadColor.secondary)
            if hub.hasToken {
                Button { hub.running ? hub.cancel() : hub.start() } label: {
                    HStack {
                        Image(systemName: "network")
                        Text(hub.running ? "Syncing… (tap to stop)" : "Sync with the hub")
                        Spacer()
                        Image(systemName: hub.running ? "stop.circle" : "arrow.triangle.2.circlepath").foregroundColor(PadColor.secondary)
                    }
                    .font(.lg(.title3)).padding(16).frame(maxWidth: 520)
                    .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .foregroundColor(PadColor.text)
            }
            Button { hub.showSettings = true } label: {
                Label(hub.hasToken ? "Hub token and options" : "Enter the hub token", systemImage: "key")
                    .font(.lg(.callout))
            }
            .foregroundColor(hub.hasToken ? PadColor.secondary : PadColor.text)
            Button { Recorder.shared.showList = true } label: {
                Label("Recordings (● REC)", systemImage: "waveform").font(.callout)
            }
            .foregroundColor(PadColor.secondary)
            HubProgressView()
        }
    }
}

/// Progress bar and last message.
struct HubProgressView: View {
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        if let p = hub.progress, p.filesTotal > 0 {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))).frame(maxWidth: 520)
                Text("\(p.files)/\(p.filesTotal) · \(p.done / 1_000_000)/\(p.total / 1_000_000) MB · \(p.file)")
                    .font(.lg(.footnote)).foregroundColor(PadColor.secondary).lgFit()
            }
        }
        if let msg = hub.message {
            Text(msg).font(.lg(.callout)).foregroundColor(PadColor.secondary)
        }
    }
}

/// Session menu entries (Standalone mode).
struct HubMenuItems: View {
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        if hub.hasToken {
            Button(hub.running ? "Hub: syncing…" : "Sync with the hub") { hub.start() }
                .disabled(hub.running)
        }
        Button(hub.hasToken ? "Hub token…" : "Enter the hub token…") { hub.showSettings = true }
    }
}

/// The settings sheet hangs from the root: opens from the menu or from the connection screen.
struct HubSheetHost: ViewModifier {
    @ObservedObject var hub = HubSync.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: $hub.showSettings) { HubSettingsSheet() }
    }
}

/// Hub address and token (kept in the iPad Keychain; it doesn't leave from here).
struct HubSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var hub = HubSync.shared
    @State private var url = HubConfig.urlString
    @State private var token = ""
    @State private var whole = HubConfig.wholeLibrary
    @State private var used = HubSync.downloadedBytes()
    @State private var freed: String?
    @State private var test: String?
    @State private var testing = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://hub.example.com", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Address") }
                Section {
                    SecureField(hub.hasToken ? "Saved (paste another to change it)" : "Paste the token here", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Paste from the clipboard") {
                        token = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if hub.hasToken {
                        Button("Delete the token from this \(Device.name)", role: .destructive) {
                            HubKeychain.delete()
                            hub.refreshToken()
                        }
                    }
                } header: { Text("Token") } footer: {
                    Text("It is kept in this \(Device.name)’s Keychain. If it changes on the server, paste the new one here.")
                }
                Section {
                    Text("Hub samples on this \(Device.name): \(used / 1_000_000) MB")
                    Button("Free up space: delete the ones the open session does not use", role: .destructive) {
                        let r = HubSync.freeSpace(keeping: hub.keepPaths?() ?? [])
                        freed = "Deleted \(r.files) samples (\(r.bytes / 1_000_000) MB). They stay on the hub."
                        used = HubSync.downloadedBytes()
                    }
                    .disabled(hub.running)
                    if let freed { Text(freed).font(.lg(.callout)).foregroundColor(PadColor.secondary) }
                } header: { Text("Space") } footer: {
                    Text("Syncing downloads only the sessions (a few KB). A session’s samples download when you open it, and only the missing ones.")
                }
                Section {
                    Toggle("Download the whole library when syncing", isOn: $whole)
                } footer: {
                    Text("To have it all without a network. It is several GB: leave it off if the \(Device.name) is short of space.")
                }
                Section {
                    Button(testing ? "Testing…" : "Test the connection") { Task { await probe() } }.disabled(testing)
                    if let test { Text(test).font(.lg(.callout)).foregroundColor(PadColor.secondary) }
                }
            }
            .navigationTitle("LoopGrid hub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                        dismiss()
                        hub.start()
                    }
                }
            }
        }
    }

    private func save() {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { HubConfig.urlString = u }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { HubKeychain.save(t) }
        HubConfig.wholeLibrary = whole
        hub.refreshToken()
    }

    private func probe() async {
        testing = true
        defer { testing = false }
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let tok = t.isEmpty ? HubConfig.token : t else {
            test = "The address or the token is missing."
            return
        }
        do {
            let h = try await HubAPI(base: base, token: tok).health()
            test = "Connected as “\(h.device ?? "?")”: \(h.files) files, \(h.bytes / 1_000_000) MB on the hub."
        } catch {
            test = "Failed: \(error.localizedDescription)"
        }
    }
}

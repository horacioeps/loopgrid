import LoopGridRemote
import SwiftUI

/// ⓘ arriba a la derecha: versión, cuándo se compiló y qué trae cada versión.
struct AboutButton: View {
    @State private var show = false

    var body: some View {
        TouchButton { show = true } label: {
            Image(systemName: "info.circle")
                .font(.lgIcon(size: 17))
                .foregroundColor(PadColor.secondary)
                .frame(width: 30, height: 40)
        }
        .sheet(isPresented: $show) { AboutSheet() }
    }
}

enum BuildInfo {
    static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }
    /// Los pone el script de compilación (`ipad/project.yml`) en el Info.plist de la app.
    static var date: String { Bundle.main.infoDictionary?["LGBuildDate"] as? String ?? "sin fecha" }
    static var commit: String? { Bundle.main.infoDictionary?["LGCommit"] as? String }
}

struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Versión", BuildInfo.version)
                    row("Compilada", BuildInfo.date)
                    if let c = BuildInfo.commit { row("Commit", c) }
                }
                ForEach(ReleaseNotes.pad) { e in
                    Section {
                        ForEach(e.items, id: \.self) { Text($0).font(.lg(size: 15)) }
                    } header: {
                        Text("\(e.id) · \(e.date) · LoopGrid \(e.mac)")
                    }
                }
            }
            .navigationTitle(Device.appName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundColor(.secondary)
            Spacer()
            Text(v).monospacedDigit()
        }
    }
}

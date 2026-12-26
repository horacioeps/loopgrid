import LoopGridRemote
import LoopGridPadsUI
import SwiftUI

/// ⓘ arriba a la derecha: versión de LoopGrid en este Mac y qué trae cada versión.
struct MacAboutButton: View {
    /// Se abre con clic o con su tecla (<).
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        // La versión y cuándo se compiló, siempre a la vista.
        Button { keys.aboutOpen = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "info.circle").font(.lg(size: 12))
                VStack(alignment: .leading, spacing: 0) {
                    Text(MacAboutView.version).font(.lg(size: 10, weight: .bold))
                    if let b = AppInfo.built { Text(b).font(.lg(size: 8)).foregroundColor(Palette.secondary) }
                }
                .monospacedDigit().fixedSize()
            }
        }
        .buttonStyle(BarButtonStyle())
        .keyHintBelow(.about)
        .accessibilityLabel("LoopGrid \(MacAboutView.version), compilada el \(AppInfo.built ?? "?")")
        .lgHelp("LoopGrid \(MacAboutView.version), compilada el \(AppInfo.built ?? "?"). Clic: qué trae cada versión (<)")
        .popover(isPresented: $keys.aboutOpen, arrowEdge: .bottom) { MacAboutView() }
    }
}

struct MacAboutView: View {
    /// «v36» a partir de CFBundleVersion (lo pone `scripts/build-app.sh`); «sin empaquetar» desde `swift run`.
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String).map { "v\($0)" } ?? "sin empaquetar"
    }

    private struct Row: Identifiable {
        let id: String
        let title: String
        let items: [String]
    }

    private var rows: [Row] {
        ReleaseNotes.mac.map { Row(id: "mac" + $0.id, title: "\($0.mac) · \($0.date)", items: $0.items) }
            + ReleaseNotes.pad.map { Row(id: "pad" + $0.id, title: "\($0.mac) · \($0.date) · iPad \($0.id)", items: $0.items) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LoopGrid").font(.lg(size: 15, weight: .semibold))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Self.version).font(.lg(size: 15, weight: .semibold)).monospacedDigit()
                    if let b = AppInfo.built { Text("compilada el \(b)").font(.lg(size: 11)).foregroundColor(.secondary).monospacedDigit() }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.title).font(.lg(size: 11, weight: .semibold)).foregroundColor(.secondary)
                            ForEach(r.items, id: \.self) { Text("• " + $0).font(.lg(size: 13)).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(width: lgs(460), height: lgs(520))
    }
}

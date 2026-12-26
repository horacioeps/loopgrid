import LoopGridRemote
import SwiftUI

/// Subpestaña NOVEDADES: cada versión y lo que trae, en una línea por cosa, con su casilla. Un clic en el
/// texto lo despliega entero.
public struct NewsPage: View {
    @ObservedObject var news: NewsStore
    let version: String
    @State private var open: Set<String> = []

    public init(news: NewsStore, version: String) {
        self.news = news
        self.version = version
    }

    private func s(_ v: CGFloat) -> CGFloat { (v * CGFloat(LGTextScale.shared.factor)).rounded() }

    public var body: some View {
        VStack(alignment: .leading, spacing: s(10)) {
            HStack(spacing: s(12)) {
                Text("Novedades").font(.lg(size: 15, weight: .semibold))
                Text("esta es la \(version)").font(.lg(size: 12)).foregroundColor(.secondary)
                Spacer(minLength: 0)
                Text(news.pending == 0 ? "todo probado" : "\(news.pending) sin probar").font(.lg(size: 12).monospacedDigit()).foregroundColor(.secondary)
                Button { news.onlyPending.toggle() } label: {
                    HStack(spacing: s(5)) {
                        Image(systemName: news.onlyPending ? "checkmark.square.fill" : "square")
                        Text("Solo lo que falta por probar")
                        LGKeyHint("news.filter")
                    }
                    .font(.lg(size: 12))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .lgHelp("Esconde lo que ya has marcado como probado.")
            }
            HStack(spacing: s(5)) {
                LGKeyHint("news.up")
                LGKeyHint("news.down")
                LGKeyHint("news.tick")
                Text("Marca la casilla de lo que ya hayas probado. Un clic en el texto lo enseña entero.").font(.lg(size: 11)).foregroundColor(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: s(2)) {
                        ForEach(news.visible) { v in
                            header(v)
                            ForEach(v.items) { row($0) }
                        }
                        if news.visible.isEmpty {
                            Text("Todo probado. Lo de la próxima versión saldrá aquí.").font(.lg(size: 13)).foregroundColor(.secondary).padding(.vertical, s(20))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: news.cursor) { _, c in if let c { proxy.scrollTo(c, anchor: .center) } }
            }
        }
        .padding(s(12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ v: NewsStore.Version) -> some View {
        let all = news.versions.first { $0.id == v.id }?.items ?? [], done = all.filter { news.tried.contains($0.id) }.count
        return HStack(spacing: s(8)) {
            Text(v.id).font(.lg(size: 12, weight: .semibold))
            Text(v.date).font(.lg(size: 11)).foregroundColor(.secondary)
            Text("\(done)/\(all.count)").font(.lg(size: 11).monospacedDigit()).foregroundColor(done == all.count ? PadsColor.green : .secondary)
            Button(done == all.count ? "Desmarcar todo" : "Marcar todo") { news.toggle(version: v) }
                .buttonStyle(.plain).font(.lg(size: 11)).foregroundColor(.secondary)
                .lgHelp("Marca o desmarca de una vez todo lo de esta versión.")
        }
        .padding(.top, s(10))
    }

    private func row(_ i: NewsStore.Item) -> some View {
        let done = news.tried.contains(i.id), wide = open.contains(i.id)
        return HStack(alignment: .firstTextBaseline, spacing: s(8)) {
            Button { news.toggle(i.id) } label: {
                Image(systemName: done ? "checkmark.square.fill" : "square").font(.lg(size: 14))
                    .foregroundColor(done ? PadsColor.green : .secondary).frame(width: s(20), height: s(20)).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "Probado" : "Sin probar")
            .lgHelp(done ? "Probado: clic para quitar la marca" : "Marcar como probado")
            (i.title.map { Text($0).fontWeight(.semibold) + Text("  ") + Text(i.detail).foregroundColor(.secondary) } ?? Text(i.text))
                .font(.lg(size: 12))
                .strikethrough(done, color: .secondary)
                .opacity(done ? 0.55 : 1)
                .lineLimit(wide ? nil : 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if wide { open.remove(i.id) } else { open.insert(i.id) } }
        }
        .padding(.horizontal, s(6))
        .padding(.vertical, s(1))
        .background(RoundedRectangle(cornerRadius: 4).fill(news.cursor == i.id ? Color.primary.opacity(0.12) : .clear))
        .id(i.id)
    }
}

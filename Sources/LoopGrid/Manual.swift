import AppKit
import LoopGridCore
import LoopGridPadsUI
import LoopGridRemote
import SwiftUI

/// The manual: a book in Markdown (`manual/MANUAL.md`, inside the app in Resources). Help bubbles
/// lead to its sections by the name in braces in each title: `### Crossfader {#crossfader}`.
struct ManualBook {
    enum Block: Equatable {
        case paragraph(String), quote(String), code(String)
        case item(String, number: String?, level: Int)
        case table([[String]])
    }
    /// A chapter (##) or one of its sections (###).
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let chapter: Bool
        var blocks: [Block] = []
        /// All the text, for searching.
        var plain = ""
    }
    struct Chapter: Identifiable {
        let number: Int
        var sections: [Section]
        var id: String { sections[0].id }
        var title: String { sections[0].title }
    }

    var title = "Manual"
    var intro: [Block] = []
    var chapters: [Chapter] = []
    var sections: [Section] { chapters.flatMap(\.sections) }

    func section(_ id: String) -> Section? { sections.first { $0.id == id } }
    func chapter(of id: String) -> Chapter? { chapters.first { $0.sections.contains { $0.id == id } } }

    static let url: URL? = {
        if let u = Bundle.main.url(forResource: "MANUAL", withExtension: "md") { return u }
        // `swift run` and tests: that of the code.
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../manual/MANUAL.md").standardizedFileURL
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }()
    static let shared = ManualBook(url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")

    init(_ text: String) {
        var paragraph: [String] = [], code: [String]?, table: [[String]] = []
        func add(_ b: Block, _ words: String) {
            if chapters.isEmpty { intro.append(b); return }
            let c = chapters.count - 1, s = chapters[c].sections.count - 1
            chapters[c].sections[s].blocks.append(b)
            chapters[c].sections[s].plain += " " + words
        }
        func flush() {
            if !paragraph.isEmpty { let t = paragraph.joined(separator: " "); paragraph = []; add(.paragraph(t), t) }
            if !table.isEmpty { let t = table; table = []; add(.table(t), t.joined().joined(separator: " ")) }
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                flush()
                if let c = code { add(.code(c.joined(separator: "\n")), c.joined(separator: " ")); code = nil } else { code = [] }
                continue
            }
            if code != nil { code?.append(raw); continue }
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix { $0 == "#" }.count
                var name = line.dropFirst(level).trimmingCharacters(in: .whitespaces), id = ""
                if let r = name.range(of: #"\s*\{#[a-z0-9-]+\}$"#, options: .regularExpression) {
                    id = String(name[r].drop { $0 != "#" }.dropFirst().dropLast())
                    name.removeSubrange(r)
                }
                if level == 1 { title = name; continue }
                let s = Section(id: id.isEmpty ? name.lowercased() : id, title: name, chapter: level == 2, plain: name)
                if level == 2 || chapters.isEmpty { chapters.append(Chapter(number: chapters.count + 1, sections: [s])) } else { chapters[chapters.count - 1].sections.append(s) }
                continue
            }
            if line.hasPrefix("|") {
                if !paragraph.isEmpty { flush() }
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
                continue
            }
            if line.hasPrefix("> ") { flush(); let t = String(line.dropFirst(2)); add(.quote(t), t); continue }
            let level = raw.prefix { $0 == " " }.count / 2
            if line.hasPrefix("- ") { flush(); let t = String(line.dropFirst(2)); add(.item(t, number: nil, level: level), t); continue }
            if let r = line.range(of: #"^\d+\. "#, options: .regularExpression) {
                flush()
                let t = String(line[r.upperBound...])
                add(.item(t, number: String(line[r].dropLast()), level: level), t)
                continue
            }
            if !table.isEmpty { flush() }
            paragraph.append(line)
        }
        flush()
    }
}

/// The MANUAL page: where you are, what you search for and which page you came from.
final class ManualUI: ObservableObject {
    let book = ManualBook.shared
    @Published var at: String
    @Published var query = ""
    /// Goes up when the cursor is requested in the search box.
    @Published var findTick = 0
    var back = AppModel.Page.clips

    init() { at = ManualBook.shared.sections.first?.id ?? "" }

    var found: [ManualBook.Section] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return book.sections.filter { s in words.allSatisfy { s.plain.localizedStandardContains($0) } }
    }

    func move(_ d: Int) {
        let all = query.isEmpty ? book.sections : found
        guard !all.isEmpty else { return }
        let i = all.firstIndex { $0.id == at } ?? (d > 0 ? -1 : 0)
        at = all[min(max(0, i + d), all.count - 1)].id
    }
}

extension AppModel {
    /// Opens the manual at a section (a bubble's link, the Help menu).
    func openManual(_ topic: String? = nil) {
        if page != .manual { manual.back = page }
        if let topic, manual.book.section(topic) != nil {
            manual.query = ""
            manual.at = topic
        }
        KeyboardMap.shared.panel = nil
        page = .manual
    }

    func performManual(_ id: String) {
        switch id {
        case "manual.up": manual.move(-1)
        case "manual.down": manual.move(1)
        case "manual.find": manual.findTick += 1
        case "manual.file": if let u = ManualBook.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        default: page = manual.back
        }
    }
}

struct ManualPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ui: ManualUI
    @FocusState private var finding: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            index.frame(width: lgs(270))
            text
        }
        .onChange(of: ui.findTick) { finding = true }
    }

    // MARK: Index

    private var index: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                button("manual.back", "Back")
                button("manual.file", "View the file")
            }
            HStack(spacing: 6) {
                TextField("Search the manual", text: $ui.query)
                    .textFieldStyle(.plain).font(.lg(size: 12)).focused($finding)
                    .onSubmit { if let f = ui.found.first { ui.at = f.id }; finding = false }
                    .onExitCommand { ui.query = ""; finding = false }
                if ui.query.isEmpty { KeyHint(.ui("manual.find")) } else {
                    Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Palette.secondary) }.buttonStyle(.plain).lgHelp("Clears the search.")
                }
            }
            .padding(.horizontal, 8).frame(height: lgs(26))
            .background(RoundedRectangle(cornerRadius: 5).fill(Palette.panel))
            .lgHelp("Searches for words in the whole manual. ⏎: go to the first match.")
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if ui.query.isEmpty {
                            ForEach(ui.book.chapters) { c in
                                let open = c.sections.contains { $0.id == ui.at }
                                entry(c.sections[0], "\(c.number). \(c.title)", bold: true)
                                if open { ForEach(c.sections.dropFirst()) { entry($0, $0.title, bold: false) } }
                            }
                        } else {
                            Text(ui.found.isEmpty ? "Not in the manual" : "\(ui.found.count) section\(ui.found.count == 1 ? "" : "s")")
                                .font(.lg(size: 11)).foregroundColor(Palette.secondary).padding(.bottom, 4)
                            ForEach(ui.found) { entry($0, $0.title, bold: $0.chapter) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: ui.at) { _, v in proxy.scrollTo("i." + v) }
            }
        }
    }

    private func entry(_ s: ManualBook.Section, _ title: String, bold: Bool) -> some View {
        Button { ui.at = s.id } label: {
            Text(title).font(.lg(size: 12, weight: bold ? .semibold : .regular))
                .foregroundColor(ui.at == s.id || bold ? Palette.text : Palette.secondary)
                .multilineTextAlignment(.leading)
                .padding(.leading, bold ? 8 : 24).padding(.trailing, 6).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 4).fill(ui.at == s.id ? Palette.clip : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("i." + s.id)
        .lgHelp("Goes to the section “\(s.title)” (↑ ↓).")
    }

    private func button(_ id: String, _ title: String) -> some View {
        Button { model.performManual(id) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip() }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }

    // MARK: Text

    /// The whole chapter, positioned at its section.
    private var text: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: lgs(9)) {
                    if let c = ui.book.chapter(of: ui.at) {
                        if c.number == 1 {
                            Text(ui.book.title).font(.lg(size: 26, weight: .bold))
                            ForEach(Array(ui.book.intro.enumerated()), id: \.offset) { ManualBlock(block: $1) }
                        }
                        ForEach(c.sections) { s in
                            Text(s.chapter ? "\(c.number). \(s.title)" : s.title)
                                .font(.lg(size: s.chapter ? 21 : 15, weight: .bold))
                                .padding(.top, lgs(s.chapter ? 6 : 14))
                                .id(s.id)
                            ForEach(Array(s.blocks.enumerated()), id: \.offset) { ManualBlock(block: $1) }
                        }
                    } else {
                        Text("The manual file is missing.")
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: lgs(760), alignment: .leading)
                .padding(.horizontal, 24).padding(.vertical, 14)
                .padding(.bottom, lgs(320)) // so the last section can also end up at the top
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(ui.book.chapter(of: ui.at)?.id ?? "")
            .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel.opacity(0.5)))
            .onAppear { go(proxy) }
            .onChange(of: ui.at) { go(proxy) }
        }
        .lgHelpArea("The text of the manual. On the left, the table of contents.")
    }

    private func go(_ proxy: ScrollViewProxy) {
        // The chapter may have just changed: it is positioned once it is in place.
        DispatchQueue.main.async { proxy.scrollTo(ui.at, anchor: .top) }
    }
}

private struct ManualBlock: View {
    let block: ManualBook.Block

    static func rich(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        switch block {
        case .paragraph(let t): Text(Self.rich(t)).font(.lg(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .quote(let t):
            Text(Self.rich(t)).font(.lg(size: 12.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12).padding(.vertical, 4)
                .overlay(alignment: .leading) { Rectangle().fill(Palette.queued).frame(width: 3) }
        case .code(let t):
            Text(t).font(.lg(size: 12).monospaced()).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(Palette.background))
        case .item(let t, let n, let level):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(n ?? "•").font(.lg(size: 13)).foregroundColor(Palette.secondary)
                Text(Self.rich(t)).font(.lg(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 6 + 18 * CGFloat(level))
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 6) {
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(rows[r].indices, id: \.self) { c in
                            Text(Self.rich(rows[r][c])).font(.lg(size: 12.5, weight: r == 0 ? .semibold : .regular))
                                .foregroundColor(r == 0 ? Palette.secondary : Palette.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if r < rows.count - 1 { Divider() }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 5).fill(Palette.panel))
        }
    }
}

// MARK: - Settings

/// The gear at the top right (⌥< or ⌘,).
struct SettingsButton: View {
    let model: AppModel
    @ObservedObject private var keys = KeyboardMap.shared

    var body: some View {
        Button { keys.toggle(.settings, model: model) } label: { Image(systemName: "gearshape").font(.lg(size: 12)) }
            .buttonStyle(BarButtonStyle(on: keys.panel == .settings))
            .keyHintBelow(.ui("settings"))
            .lgAnchor("settings")
            .accessibilityLabel("Settings")
            .lgHelp("Settings: how long the help takes to come out, the text size, the keys drawn on controls and the order of the clips.")
    }
}

struct SettingsPanel: View {
    let model: AppModel
    @ObservedObject var session: SessionController
    @ObservedObject private var keys = KeyboardMap.shared
    @ObservedObject private var help = HoverHelp.shared
    private var scale: LGTextScale { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader(title: "Settings")
            row("Help bubbles") { chip("set.help", help.on ? "On" : "Off", on: help.on) }
            row("They come out when you keep the mouse still") {
                chip("set.delay-", "−")
                Text("\(Int(help.delay)) s").font(.lg(size: 13, weight: .semibold).monospacedDigit()).frame(width: lgs(40))
                    .lgHelp("Seconds you have to keep the mouse still for the bubble to come out.")
                chip("set.delay+", "+")
            }
            .opacity(help.on ? 1 : 0.5)
            Divider()
            row("Text size") {
                chip("set.text-", "A−")
                Text(scale.percentText).font(.lg(size: 12).monospacedDigit()).frame(width: lgs(46))
                chip("set.text+", "A+")
            }
            row("Keys drawn on the controls") { chip("set.hints", keys.showHints ? "Visible" : "Hidden", on: keys.showHints) }
            Divider()
            row("Clips in each column, from soft to loud") { chip("set.sort", session.autoSort ? "Always" : "No", on: session.autoSort) }
            Text("The order is saved with each session; the rest applies to all of them.").font(.lg(size: 11)).foregroundColor(Palette.secondary)
        }
        .font(.lg(size: 12))
        .padding(14)
        .frame(width: lgs(440))
        .foregroundColor(Palette.text)
        .background(Palette.background)
        .lgManual("ajustes")
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 6) {
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            control()
        }
        .frame(height: lgs(24))
    }

    private func chip(_ id: String, _ title: String, on: Bool = false) -> some View {
        Button { keys.perform(.ui(id), model: model) } label: { HStack(spacing: 4) { Text(title); KeyHint(.ui(id)) }.barChip(on: on) }
            .buttonStyle(.plain).lgHelp(ControlHelp.text(id))
    }
}

extension AppModel {
    func performSetting(_ id: String) {
        let help = HoverHelp.shared
        switch id {
        case "set.help": help.on.toggle()
        case "set.delay-": help.changeDelay(by: -1)
        case "set.delay+": help.changeDelay(by: 1)
        case "set.text-": LGTextScale.shared.change(by: -1)
        case "set.text+": LGTextScale.shared.change(by: 1)
        case "set.hints": KeyboardMap.shared.showHints.toggle()
        case "set.sort": visibleSession.setAutoSort(!visibleSession.autoSort)
        default: break
        }
    }
}

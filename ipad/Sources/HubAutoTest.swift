import Foundation
import LoopGridCore
import LoopGridRemote

/// `-autotest-hub -hub URL -hubtoken T`: Standalone mode against a test hub (with the
/// library uploaded by `hub_push.py`). Downloads, checks hashes and no duplicates, resumes a
/// cut download, opens a session offline, saves with _vN and uploads without overwriting; and
/// creates a column mashup with two hub songs (mashups/, opens, syncs and saves _v2).
/// Writes PASS/FAIL to the console and at the end “AUTOTEST n/m”.
extension AutoTest {
    static func runHub(_ model: PadModel) {
        Task { @MainActor in await hubSteps(model) }
    }

    @MainActor
    private static func hubSteps(_ model: PadModel) async {
        var results: [String] = []
        var passed = 0
        let t0 = Date()
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1 }
            let line = "\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)") (\(Int(Date().timeIntervalSince(t0) * 1000)) ms)"
            results.append(line)
            print(line)
        }
        func waitUntil(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if cond() { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return cond()
        }
        func finish() {
            print("AUTOTEST \(passed)/\(results.count)\n" + results.joined(separator: "\n"))
        }

        let url = HubConfig.overrideURL ?? HubConfig.urlString
        guard let api = HubConfig.api() else {
            check("hub: -hub URL -hubtoken T are needed", false)
            return finish()
        }
        HubSync.shared.refreshToken()
        _ = await waitUntil(10) { LocalStore.isReady }

        // 1. Permissions.
        let health = try? await api.health()
        check("hub: health with the token", health?.ok == true, health.map { "\($0.files) files" } ?? "")
        var unauthorized = false
        do { _ = try await HubAPI(base: api.base, token: "token-que-no-vale-0000").health() } catch let e as HubError {
            unauthorized = e.status == 401
        } catch {}
        check("hub: a bad token gives 401", unauthorized)

        // 2. First pass.
        guard let manifest = try? await api.manifest() else {
            check("hub: manifest", false)
            return finish()
        }
        let hubSessions = manifest.keys.filter(HubWorker.isSession).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        let r1 = await HubSync.shared.sync()
        check("hub: first pass", r1.error == nil && r1.sessions == hubSessions.count,
              "\(r1.sessions) sessions, \(r1.downloaded) samples (\(r1.bytes / 1_000_000) MB), \(r1.adopted) were already there, error \(r1.error ?? "-")")
        check("hub: the pass does not download samples (little room on the iPad)", r1.downloaded == 0 || HubConfig.wholeLibrary,
              "\(r1.downloaded) downloaded")
        let names = Set(LocalStore.sessionNames)
        // Opening a session downloads only its samples.
        guard let opened = hubSessions.sorted().first else { return finish() }
        let rf = await HubSync.shared.fetch(opened)
        check("hub: opening “\(opened)” downloads only its samples", rf.error == nil && rf.downloaded + rf.adopted > 0,
              "\(rf.downloaded) downloaded (\(rf.bytes / 1_000_000) MB), \(rf.adopted) were already there")
        check("hub: its sessions in the \(Device.name) list", Set(hubSessions).isSubset(of: names) && Set(model.localSessions) == names)

        var slotFiles = 0, slotMissing = 0
        for n in [opened] {
            guard let d = try? Data(contentsOf: LocalStore.sessionURL(n)),
                  let f = try? JSONDecoder().decode(SessionController.File.self, from: d) else { slotMissing += 1; continue }
            for e in f.slots {
                slotFiles += 1
                if !FileManager.default.fileExists(atPath: e.path) { slotMissing += 1 }
            }
        }
        check("hub: that session's samples are on the \(Device.name)", slotMissing == rf.missing && slotFiles > 0,
              "\(slotFiles) cells, \(slotMissing) missing (\(rf.missing) were not on the hub)")

        let idx = HubLocal.load()
        let sample = idx.files.filter { !$0.key.hasSuffix(".json") }.sorted { $0.key < $1.key }.prefix(20)
        func want(_ rel: String, _ e: HubLocal.Entry) -> String? {
            e.local.hasSuffix(".flac") ? manifest[rel]?.flac?.sha256 : manifest[rel]?.sha256
        }
        let shaOK = sample.allSatisfy { rel, e in HubLocal.sha256(file: HubLocal.absolute(e.local)) == want(rel, e) }
        check("hub: same fingerprints as on the hub", !sample.isEmpty && shaOK, "\(sample.count) checked")
        let flacs = idx.files.values.filter { $0.local.hasSuffix(".flac") }
        let withFlac = manifest.values.filter { $0.flac != nil }.count
        check("hub: downloads the FLAC copy when there is one", withFlac == 0 || !flacs.isEmpty,
              "\(flacs.count) in FLAC (the hub has \(withFlac) copies)")

        // What has a Mac path lives where the Mac copy would put it, not also in Hub/.
        let fm = FileManager.default
        let outside = idx.files.filter { !$0.value.local.hasPrefix("Hub/") && !$0.value.local.hasSuffix(".flac") }
        let dup = outside.keys.filter { fm.fileExists(atPath: HubLocal.hubDir.appendingPathComponent($0).path) }
        let copied = LocalStore.index()
        let shared = outside.values.filter { e in copied.keys.contains { LocalStore.localURL(forMacPath: $0).path == HubLocal.absolute(e.local).path } }
        check("hub: no duplicates and shared with the Mac's copy", dup.isEmpty && shared.count == outside.count,
              "\(outside.count) in Samples, \(dup.count) repeated in Hub/")

        // 3. Second pass: nothing to do.
        let r2 = await HubSync.shared.sync()
        let r2b = await HubSync.shared.fetch(opened)
        check("hub: a second pass and opening again download and upload nothing", r2.error == nil && r2.downloaded == 0 && r2.uploaded == 0 && r2b.downloaded == 0,
              "\(r2.downloaded) downloaded, \(r2.uploaded) uploaded")

        // 4. Download cut halfway: carries on where it was.
        if let (rel, e) = HubLocal.load().files.filter({ !$0.key.hasSuffix(".json") }).max(by: { $0.value.size < $1.value.size }),
           let data = try? Data(contentsOf: HubLocal.absolute(e.local)) {
            let half = data.count / 2
            try? fm.createDirectory(at: HubLocal.partialsDir, withIntermediateDirectories: true)
            let partialSha = e.local.hasSuffix(".flac") ? (manifest[rel]?.flac?.sha256 ?? e.sha) : e.sha
            try? data.prefix(half).write(to: HubLocal.partialsDir.appendingPathComponent("\(partialSha).parcial"))
            try? fm.removeItem(at: HubLocal.absolute(e.local))
            HubLocal.update { $0.files[rel] = nil }
            let r3 = await HubSync.shared.fetch(opened)
            let back = HubLocal.load().files[rel]
            check("hub: download resumed halfway", r3.error == nil && r3.downloaded == 1 && r3.resumedBytes == half
                  && back.flatMap { HubLocal.sha256(file: HubLocal.absolute($0.local)) } == partialSha,
                  "\(rel): \(half) of \(data.count) bytes were already there")
        } else {
            check("hub: download resumed halfway", false, "there are no samples")
        }

        // 5. Offline: the pass fails with a notice and what was downloaded still works.
        HubConfig.overrideURL = "http://127.0.0.1:9"
        let r4 = await HubSync.shared.sync()
        check("hub: without a network it warns and deletes nothing", r4.error != nil && Set(LocalStore.sessionNames) == names, r4.error ?? "")
        guard let first = hubSessions.sorted().first else { return finish() }
        let t1 = Date()
        model.playLocal(first, silent: true)
        let loaded = await waitUntil(120) {
            model.connected && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let ready = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        check("hub: without a network it opens “\(first)” and loads", loaded && ready > 0,
              "\(ready) clips in \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
        HubConfig.overrideURL = url

        // 6. Save on the iPad: new _vN, goes up to ipad/sesiones/ and isn't overwritten.
        let before = model.state?.title ?? ""
        model.send(.setVolume(track: 0, db: -7))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        let saved = await waitUntil(5) { (model.state?.title ?? before) != before }
        let v1 = model.state?.title ?? ""
        check("hub: saving on the \(Device.name) gives _vN", saved && v1.range(of: #"_v\d+$"#, options: .regularExpression) != nil
              && LocalStore.sessionNames.contains(v1), "“\(before)” → “\(v1)”")
        try? await Task.sleep(nanoseconds: 1_500_000_000) // let the automatic upload run
        let r5 = await HubSync.shared.sync()
        let m5 = (try? await api.manifest()) ?? [:]
        let rel1 = "ipad/sesiones/\(v1).json".precomposedStringWithCanonicalMapping
        var relOK = false
        if let d = try? await api.data(rel1), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            relOK = !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && m5[$0] != nil } && (obj["hub"] as? [String: Any])?["aparato"] != nil
        }
        check("hub: the session is uploaded to ipad/sesiones with hub paths", r5.error == nil && m5[rel1] != nil && relOK,
              "uploads \(r5.uploaded), samples uploaded \(r5.uploadedSamples)")
        let r6 = await HubSync.shared.sync()
        check("hub: it does not upload it again", r6.error == nil && r6.uploaded == 0)

        model.send(.setVolume(track: 0, db: -8))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        _ = await waitUntil(5) { (model.state?.title ?? v1) != v1 }
        let v2 = model.state?.title ?? ""
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        _ = await HubSync.shared.sync()
        let m7 = (try? await api.manifest()) ?? [:]
        check("hub: saving again gives another _vN and does not overwrite the uploaded one", v2 != v1 && m7[rel1]?.sha256 == m5[rel1]?.sha256
              && m7["ipad/sesiones/\(v2).json".precomposedStringWithCanonicalMapping] != nil, "«\(v1)» → «\(v2)»")

        // 6b. ● REC: the recording uploads on its own to grabaciones/<aparato>/ and isn't re-uploaded.
        model.send(.launchScene(scene: 0))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let recStarted = Recorder.shared.start()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let recURL = Recorder.shared.stop()
        let recName = recURL?.lastPathComponent ?? ""
        let recSha = recURL.flatMap { HubLocal.sha256(file: $0) }
        let recLen = recURL.flatMap { Recordings.measure($0, rms: true) }
        check("hub: recording 2 s leaves a WAV with sound", recStarted && recURL != nil && abs((recLen?.seconds ?? 0) - 2) < 0.35 && (recLen?.rms ?? 0) > 0.003,
              "\(recName): \(String(format: "%.2f s, RMS %.4f", recLen?.seconds ?? 0, recLen?.rms ?? 0))")
        let recPending = HubLocal.load().recordings[recName] == ""
        try? await Task.sleep(nanoseconds: 1_500_000_000) // let the automatic upload run
        _ = await HubSync.shared.sync()
        let m8 = (try? await api.manifest()) ?? [:]
        let recRel = HubLocal.load().recordingsAs[recName] ?? Recordings.hubPath(recName)
        check("hub: the recording is uploaded to grabaciones/\(Device.name)/", recPending && recRel.hasPrefix("grabaciones/\(Device.name)/")
              && m8[recRel]?.sha256 == recSha && HubLocal.load().recordings[recName] == recSha
              && Recordings.list().first { $0.name == recName }?.uploadedAs == recRel, recRel)
        let rRec = await HubSync.shared.sync()
        check("hub: it does not upload the recording again", rRec.error == nil && rRec.uploadedRecordings == 0 && HubLocal.load().recordings[recName] == recSha)
        // Deleted here, it stays in the hub.
        Recordings.delete(recName)
        let mRec = (try? await api.manifest()) ?? [:]
        check("hub: deleting the local copy does not remove it from the hub", recURL.map { !FileManager.default.fileExists(atPath: $0.path) } == true && mRec[recRel] != nil)

        model.send(.stopAll)

        // 7. Free up space: the open session's files stay; the rest is deleted and returns on opening.
        let keep = HubSync.shared.keepPaths?() ?? []
        let kept = HubSync.freeSpace(keeping: keep)
        check("hub: freeing up space respects the open session", kept.files == 0 || !keep.isEmpty, "\(kept.files) deleted")
        let freedAll = HubSync.freeSpace(keeping: [])
        check("hub: freeing everything leaves 0 MB from the hub", freedAll.files > 0 && HubSync.downloadedBytes() == 0, "\(freedAll.files) deleted (\(freedAll.bytes / 1_000_000) MB)")
        // 8. Open without waiting: the session opens before downloads finish and the clips come in
        // as they arrive, scene 1 first.
        let t2 = Date()
        model.playLocal(opened, silent: true)
        let early = await waitUntil(60) { model.connected && model.state?.title == opened }
        let openMs = Int(Date().timeIntervalSince(t2) * 1000)
        let downloading = HubSync.shared.running
        check("hub: the session opens without waiting for the samples", early && downloading, "opened in \(openMs) ms, still downloading: \(downloading)")
        let all = await waitUntil(180) {
            !HubSync.shared.running && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let readyNow = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        check("hub: the clips come in as they arrive and all of them finish", all && readyNow >= ready,
              "\(readyNow) ready (before \(ready)) in \(Int(Date().timeIntervalSince(t2) * 1000)) ms")
        check("hub: the FLAC clip's name has no “.wav”", model.state?.slots.flatMap { $0 }.allSatisfy { !$0.name.hasSuffix(".wav") } == true)

        // 9. Column mashup (`MashupColumns.swift`): two hub songs → one grid in mashups/.
        model.send(.stopAll)
        let temas = manifest.keys.filter { $0.hasPrefix("sesiones/") && HubWorker.isSession($0) }.map(HubWorker.sessionName).sorted()
        guard temas.count >= 2, let sa = MashupColumns.source(temas[0]), let sb = MashupColumns.source(temas[1]) else {
            check("mashup: two songs are needed on the hub", false, "\(temas)")
            return finish()
        }
        let src = [sa, sb]
        let cols = MashupColumns.propose(sa, sb)
        let kinds = cols.map { src[$0.from].instrument($0.track) }
        let desc = cols.map { "\($0.from == 0 ? "A" : "B"):\(src[$0.from].label($0.track))" }.joined(separator: " ")
        check("mashup: proposal with drums and bass from A, vocals from B and a single bass",
              cols.count == 8 && Set(cols).count == 8 && MashupColumns.bassCount(cols, src) == 1
              && zip(cols, kinds).contains { $0.0.from == 0 && $0.1 == .drums } && zip(cols, kinds).contains { $0.0.from == 0 && $0.1 == .bass }
              && zip(cols, kinds).contains { $0.0.from == 1 && $0.1 == .voice } && !kinds.contains(.full), desc)
        let mBpm = MashupColumns.middleBpm(sa.bpm, sb.bpm)
        let mKey = MashupColumns.voiceKey(cols, src)
        check("mashup: in-between tempo and the key of the vocals", mBpm >= min(sa.bpm, sb.bpm).rounded(.down) && mBpm <= max(sa.bpm, sb.bpm).rounded(.up) && mKey == sb.key,
              "\(sa.bpm) and \(sb.bpm) → \(mBpm); \(mKey)")
        let label = "Test \(sa.prefix) x \(sb.prefix)"
        let made: MashupColumns.Created
        do { made = try await MashupColumns.create(src, cols: cols, bpm: mBpm, key: mKey, label: label) } catch {
            check("mashup: create", false, error.localizedDescription)
            return finish()
        }
        let relM = "mashups/\(made.name).json".precomposedStringWithCanonicalMapping
        let mm = (try? await api.manifest()) ?? [:]
        var metaOK = false, pathsOK = false
        if let d = try? await api.data(relM), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let meta = obj["mashup"] as? [String: Any]
            metaOK = meta?["kind"] as? String == "columnas"
                && (meta?["a"] as? [String: Any])?["rel"] as? String == "sesiones/\(temas[0]).json"
                && (meta?["b"] as? [String: Any])?["rel"] as? String == "sesiones/\(temas[1]).json"
                && (obj["tracks"] as? [Any])?.count == 8 && (obj["bpm"] as? NSNumber)?.doubleValue == mBpm
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            pathsOK = !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && mm[$0] != nil }
        }
        check("mashup: is uploaded to mashups/ with “kind: columnas” and both songs", made.uploaded && mm[relM] != nil && metaOK && pathsOK,
              "“\(made.name)”, hub paths \(pathsOK)")
        let t3 = Date()
        model.playLocal(made.name, silent: true)
        let mOpen = await waitUntil(180) {
            model.connected && model.state?.title == made.name && !HubSync.shared.running
                && model.state?.slots.flatMap { $0 }.contains { $0.status == "loading" } == false
        }
        let mReady = model.state?.slots.flatMap { $0 }.filter { $0.status == "ready" }.count ?? 0
        let names8 = model.state?.tracks.map(\.name) ?? []
        check("mashup: opens right away and loads the samples of both songs", mOpen && mReady > 0
              && names8.contains { $0.hasPrefix(sa.prefix) } && names8.contains { $0.hasPrefix(sb.prefix) },
              "\(mReady) clips in \(Int(Date().timeIntervalSince(t3) * 1000)) ms; \(names8.joined(separator: ", "))")
        model.send(.stopAll)

        // Another device: without the local copy, the pass brings it and it shows in MASHUPS.
        try? fm.removeItem(at: LocalStore.sessionURL(made.name))
        try? fm.removeItem(at: HubLocal.hubDir.appendingPathComponent(relM))
        HubLocal.update { $0.files[relM] = nil; $0.sessions[made.name] = nil }
        SessionCatalog.invalidate()
        let r8 = await HubSync.shared.sync()
        let cat = SessionCatalog.list(LocalStore.sessionNames, fresh: true)
        let entry = cat.first { $0.name == made.name }
        check("mashup: after syncing it shows in MASHUPS", r8.error == nil && entry?.kind == .mashup && entry?.mashupKind == "columnas"
              && cat.first { $0.name == temas[0] }?.kind == .tema && model.localSessions.contains(made.name),
              "\(entry.map { "\($0.kind)" } ?? "not there"); songs \(cat.filter { $0.kind == .tema }.count), sessions \(cat.filter { $0.kind == .sesion }.count), mashups \(cat.filter { $0.kind == .mashup }.count)")

        // Save changes: another _vN, also in mashups/ (not ipad/sesiones), without overwriting the first.
        let shaM = mm[relM]?.sha256
        model.send(.setVolume(track: 0, db: -9))
        _ = await waitUntil(5) { model.state?.dirty == true }
        model.send(.saveSession)
        _ = await waitUntil(5) { (model.state?.title ?? made.name) != made.name }
        let mv2 = model.state?.title ?? ""
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let r9 = await HubSync.shared.sync()
        let m9 = (try? await api.manifest()) ?? [:]
        let relV2 = "mashups/\(mv2).json".precomposedStringWithCanonicalMapping
        var v2OK = false
        if let d = try? await api.data(relV2), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let meta = obj["mashup"] as? [String: Any]
            let paths = (obj["slots"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            v2OK = meta?["kind"] as? String == "columnas" && meta?["de"] as? String == made.name
                && !paths.isEmpty && paths.allSatisfy { !$0.hasPrefix("/") && m9[$0] != nil }
        }
        check("mashup: saving again gives _v2 in mashups/ and does not overwrite", r9.error == nil && mv2 == "\(made.name)_v2" && v2OK
              && m9["ipad/sesiones/\(mv2).json".precomposedStringWithCanonicalMapping] == nil && m9[relM]?.sha256 == shaM,
              "“\(made.name)” → “\(mv2)”")
        let again = try? await MashupColumns.create(src, cols: cols, bpm: mBpm, key: mKey, label: label)
        let m10 = (try? await api.manifest()) ?? [:]
        check("mashup: the same name again comes out with another _vN", again != nil && again?.name != made.name && again?.name != mv2
              && m10["mashups/\(again?.name ?? "").json".precomposedStringWithCanonicalMapping] != nil && m10[relM]?.sha256 == shaM,
              "“\(again?.name ?? "-")”")

        model.send(.stopAll)
        // 9. Two decks: load B, save the mashup to the hub and open it again (`PlatosAutoTest.swift`).
        await platosSteps(model, check: check)
        finish()
    }
}

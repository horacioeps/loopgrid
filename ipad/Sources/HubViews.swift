import LoopGridRemote
import SwiftUI
import UIKit

/// Modo Autónomo, pantalla de conexión: el HUB del VPS como otra fuente, junto al Mac.
struct HubSection: View {
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Hub en internet (\(HubConfig.host))").font(.lg(.headline)).foregroundColor(PadColor.secondary)
            if hub.hasToken {
                Button { hub.running ? hub.cancel() : hub.start() } label: {
                    HStack {
                        Image(systemName: "network")
                        Text(hub.running ? "Sincronizando… (tocar para parar)" : "Sincronizar con el hub")
                        Spacer()
                        Image(systemName: hub.running ? "stop.circle" : "arrow.triangle.2.circlepath").foregroundColor(PadColor.secondary)
                    }
                    .font(.lg(.title3)).padding(16).frame(maxWidth: 520)
                    .background(PadColor.panel).clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .foregroundColor(PadColor.text)
            }
            Button { hub.showSettings = true } label: {
                Label(hub.hasToken ? "Token y opciones del hub" : "Poner el token del hub", systemImage: "key")
                    .font(.lg(.callout))
            }
            .foregroundColor(hub.hasToken ? PadColor.secondary : PadColor.text)
            Button { Recorder.shared.showList = true } label: {
                Label("Grabaciones (● REC)", systemImage: "waveform").font(.callout)
            }
            .foregroundColor(PadColor.secondary)
            HubProgressView()
        }
    }
}

/// Barra de progreso y último mensaje.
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

/// Entradas del menú de la sesión (modo Autónomo).
struct HubMenuItems: View {
    @ObservedObject var hub = HubSync.shared

    var body: some View {
        if hub.hasToken {
            Button(hub.running ? "Hub: sincronizando…" : "Sincronizar con el hub") { hub.start() }
                .disabled(hub.running)
        }
        Button(hub.hasToken ? "Token del hub…" : "Poner el token del hub…") { hub.showSettings = true }
    }
}

/// La hoja de ajustes cuelga de la raíz: se abre desde el menú o desde la pantalla de conexión.
struct HubSheetHost: ViewModifier {
    @ObservedObject var hub = HubSync.shared

    func body(content: Content) -> some View {
        content.sheet(isPresented: $hub.showSettings) { HubSettingsSheet() }
    }
}

/// Dirección del hub y token (se guarda en el Llavero del iPad; no sale de aquí).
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
                } header: { Text("Dirección") }
                Section {
                    SecureField(hub.hasToken ? "Guardado (pega otro para cambiarlo)" : "Pega aquí el token", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Pegar del portapapeles") {
                        token = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if hub.hasToken {
                        Button("Borrar el token de este \(Device.name)", role: .destructive) {
                            HubKeychain.delete()
                            hub.refreshToken()
                        }
                    }
                } header: { Text("Token") } footer: {
                    Text("Se guarda en el Llavero de este \(Device.name). Si se cambia en el servidor, pega aquí el nuevo.")
                }
                Section {
                    Text("Samples del hub en este \(Device.name): \(used / 1_000_000) MB")
                    Button("Liberar espacio: borrar los que no usa la sesión abierta", role: .destructive) {
                        let r = HubSync.freeSpace(keeping: hub.keepPaths?() ?? [])
                        freed = "Borrados \(r.files) samples (\(r.bytes / 1_000_000) MB). Siguen en el hub."
                        used = HubSync.downloadedBytes()
                    }
                    .disabled(hub.running)
                    if let freed { Text(freed).font(.lg(.callout)).foregroundColor(PadColor.secondary) }
                } header: { Text("Espacio") } footer: {
                    Text("Al sincronizar solo bajan las sesiones (unos KB). Los samples de una sesión bajan al abrirla, y solo los que falten.")
                }
                Section {
                    Toggle("Bajar toda la librería al sincronizar", isOn: $whole)
                } footer: {
                    Text("Para tenerlo todo sin red. Son varios GB: déjalo sin marcar si el \(Device.name) va justo de sitio.")
                }
                Section {
                    Button(testing ? "Probando…" : "Probar la conexión") { Task { await probe() } }.disabled(testing)
                    if let test { Text(test).font(.lg(.callout)).foregroundColor(PadColor.secondary) }
                }
            }
            .navigationTitle("Hub de LoopGrid")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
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
            test = "Falta la dirección o el token."
            return
        }
        do {
            let h = try await HubAPI(base: base, token: tok).health()
            test = "Conectado como «\(h.device ?? "?")»: \(h.files) ficheros, \(h.bytes / 1_000_000) MB en el hub."
        } catch {
            test = "No se pudo: \(error.localizedDescription)"
        }
    }
}

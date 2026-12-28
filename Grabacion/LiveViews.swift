import GrabacionCore
import SwiftUI
import UIKit

/// Where to broadcast and with what, shown before going on air.
struct BroadcastSection: View {
    @Bindable var live: LiveModel
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Transmisión").font(.headline)
            SecureField(live.hasSecret ? "Clave guardada. Escribí otra para cambiarla" : "Clave de transmisión", text: $typed)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(save)
                .fieldStyle()
            HStack(spacing: 8) {
                Button("Pegar") {
                    if let text = UIPasteboard.general.string { live.keep(text) }
                    typed = ""
                }
                .buttonStyle(.pad(fill: true))
                if !typed.isEmpty {
                    Button("Guardar", action: save).buttonStyle(.pad(.primary, fill: true))
                } else if live.hasSecret {
                    Button("Borrar clave") { live.forgetSecret() }.buttonStyle(.pad(fill: true))
                }
            }
            Hint(live.hasSecret ? "La clave está guardada solo en este iPhone." : "Cómo conseguirla: Ajustes › Cómo transmitir.")
            Text("Servidor").font(.subheadline).foregroundStyle(Color.muted)
            TextField("rtmps://…", text: $live.server)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit(live.tidyServer)
                .onDisappear(perform: live.tidyServer)
                .fieldStyle()
            if !live.isEncrypted {
                Warning("Con rtmp:// la clave y el video viajan sin cifrar. Usá rtmps:// si se puede.")
            }
            HStack(spacing: 8) {
                Button("Usar Facebook") { live.useFacebook() }
                    .buttonStyle(.pad(live.isFacebook ? .primary : .normal, fill: true))
                Button("Usar Restream") { live.useRestream() }
                    .buttonStyle(.pad(live.isRestream ? .primary : .normal, fill: true))
            }
            Hint("Cada servicio tiene su propia clave.")
            Picker("Calidad", selection: $live.quality) {
                ForEach(LiveQuality.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private func save() {
        live.keep(typed)
        typed = ""
    }
}

private extension View {
    func fieldStyle() -> some View {
        padding(.horizontal, 12).frame(minHeight: 48).background(Color.well, in: .rect(cornerRadius: 6))
    }
}

/// Elapsed time, state and the button to go on or off air.
struct LiveBar: View {
    let model: RecorderModel

    private var live: LiveModel { model.broadcast }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(timeText(live.startedAt.map { context.date.timeIntervalSince($0) } ?? 0))
                        .font(.title.bold()).monospacedDigit()
                }
                if live.active { Text(live.headline.0).font(.footnote).foregroundStyle(live.headline.1) }
                Spacer(minLength: 0)
                if live.active {
                    Button { model.stopBroadcast() } label: { Text("Terminar").frame(minWidth: 108) }
                        .buttonStyle(.pad())
                } else {
                    Button { model.startBroadcast() } label: { Text("Transmitir").frame(minWidth: 108) }
                        .buttonStyle(.pad(.record))
                        .disabled(
                            model.connection != .on || model.interrupted || !model.video.cameraReady
                                || !live.hasSecret
                        )
                }
            }
            if live.active {
                ForEach(warnings, id: \.self) { Warning($0) }
                if warnings.isEmpty { Hint("Dejá la pantalla prendida y la app adelante.") }
            } else if let message = live.message {
                Hint(message)
            } else {
                Hint(model.connection == .on ? "Ajustá el nivel y transmití." : "Conectá la entrada para transmitir.")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.well.ignoresSafeArea(edges: .bottom))
    }

    private var warnings: [String] {
        var list: [String] = []
        if model.connection != .on {
            list.append("Sin consola: se transmite silencio. Conectala de nuevo.")
        } else if model.interrupted {
            list.append("Una llamada u otra app usa el audio: se transmite silencio.")
        }
        if live.status?.weak == true { list.append("Conexión floja: baja la calidad de la imagen.") }
        if live.hot { list.append("El iPhone está caliente y puede bajar la calidad. Dale aire o usá 720p.") }
        if live.status?.videoStalled == true { list.append("La cámara está frenada: se ve la imagen quieta.") }
        if live.wasAway { list.append("Saliste de la app: mientras tanto la imagen quedó congelada.") }
        return list
    }
}

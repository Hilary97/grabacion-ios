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

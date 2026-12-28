import GrabacionCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: RecorderModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Dispositivo de entrada") {
                    if model.inputs.isEmpty { Hint("iOS no ofrece ninguna entrada.") }
                    ForEach(model.inputs) { input in
                        Button { model.select(input) } label: {
                            HStack {
                                Text(input.name).foregroundStyle(Color.ink)
                                Spacer()
                                if input == model.selected { Image(systemName: "checkmark") }
                            }
                        }
                        .accessibilityAddTraits(input == model.selected ? .isSelected : [])
                    }
                    Button("Actualizar dispositivos") { model.refreshInputs() }
                }
                .disabled(model.busy)
                Section("Diagnóstico USB") {
                    Text(model.diagnosis.title)
                    Hint(model.diagnosis.advice)
                }
                Section("Formato") {
                    Picker("Archivo", selection: $model.bitDepth) {
                        Text("WAV 16-bit").tag(16)
                        Text("WAV 24-bit").tag(24)
                    }
                    .disabled(model.busy)
                    Toggle(isOn: Binding(get: { model.limiterEnabled }, set: { model.changeLimiter($0) })) {
                        Text("Limitador: evita que la grabación pase de −1 dB")
                    }
                }
                Section("Cómo usarla") {
                    Text("1. Conectá el USB-B de la consola al iPhone (USB-C).")
                    Text("2. Tocá Conectar y aceptá el permiso.")
                    Text("3. Subí el nivel en la consola sin que aparezca Satura.")
                    Text("4. Tocá Ajustar nivel mientras suena la parte más fuerte.")
                    Text("5. Grabá. La toma sigue hasta que toques Detener.")
                    Text("Para video, elegí Video: graba con la cámara y el audio de la consola, y lo guarda en Fotos.")
                    Hint("El video necesita la pantalla prendida y la app adelante: si salís, bloqueás o entra una llamada, se cierra y se guarda hasta ahí.")
                    Hint("En audio podés bloquear la pantalla o usar otra app mientras grabás. Con la consola conectada, el sonido de otras apps sale por ella y podría entrar en la grabación. No cierres la app desde el selector: eso termina la toma.")
                }
                Section("Cómo transmitir") {
                    Text("Todo desde el teléfono, con Restream").fontWeight(.semibold)
                    Text("1. Una sola vez: en restream.io creá la cuenta y conectá tu perfil de Facebook.")
                    Text("2. Copiá su clave para encoder. Acá, en En vivo, tocá Usar Restream y pegala.")
                    Text("3. En cada vivo tocá Transmitir: sale solo en tu perfil.")
                    Text("Directo a Facebook").fontWeight(.semibold)
                    Text("1. En facebook.com/live/producer elegí Software de streaming y activá la clave persistente.")
                    Text("2. Acá tocá Usar Facebook, pegala y tocá Transmitir.")
                    Text("3. En cada vivo, si no sale al aire solo, confirmalo en Facebook.")
                    Text("Probá primero con la privacidad en Solo yo. No compartas la clave con nadie.")
                    Hint("Facebook puede pedir una cuenta de al menos 60 días y 100 seguidores, y corta cada transmisión a las 8 horas. Los nombres de sus menús pueden cambiar.")
                    Hint("Dejá la app adelante: si salís, la imagen se congela y el audio intenta seguir.")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.panel)
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
        }
    }
}

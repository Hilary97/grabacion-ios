import GrabacionCore
import SwiftUI

/// The panels one tap away from the viewfinder.
enum Panel: String, Identifiable {
    case settings, controls, take, video, broadcast
    var id: Self { self }
}

struct RecorderView: View {
    let model: RecorderModel
    @State private var panel: Panel?
    @State private var saved: Take?
    @Environment(\.scenePhase) private var scenePhase

    private var metering: Bool { model.connection == .on && scenePhase == .active }
    /// Their orientation is fixed when they start.
    private var holdsOrientation: Bool { model.broadcast.active || model.recording && model.mode == .video }

    var body: some View {
        // Not a Group: its modifiers would start over each time the content changes.
        ZStack {
            if model.connection == .on || model.busy {
                ViewfinderView(model: model) { panel = $0 }
            } else {
                setup
            }
        }
        .background(Color.panel.ignoresSafeArea())
        .foregroundStyle(Color.ink)
        .sheet(item: $panel) { sheet($0) }
        .task(id: metering) {
            while metering, !Task.isCancelled {
                model.updateMeters()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
        .task(id: "\(model.mode) \(metering) \(model.recording) \(model.bitDepth)") {
            while !Task.isCancelled {
                if !model.busy { model.updateRoom() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: holdsOrientation) { OrientationDelegate.hold(holdsOrientation) }
    }

    @ViewBuilder
    private func sheet(_ panel: Panel) -> some View {
        switch panel {
        case .settings: SettingsView(model: model)
        case .controls: PanelSheet(title: "Controles") { ControlsPanel(model: model) }
        case .take:
            PanelSheet(title: "Grabaciones") { TakesSection(model: model, saved: $saved) }
        case .video:
            PanelSheet(title: "Video") {
                if let file = model.video.last { VideoSection(model: model, file: file) }
            }
        case .broadcast: PanelSheet(title: "En vivo") { BroadcastSection(live: model.broadcast) }
        }
    }

    /// Nothing connected and nothing running: how to connect, and what was left from before.
    private var setup: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Grabación USB").font(.headline)
                Spacer()
                Text(model.connection == .connecting ? "Conectando" : "Sin entrada")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted)
                Button("Ajustes") { panel = .settings }.frame(minHeight: 44).padding(.leading, 8)
            }
            .padding(.horizontal, 16)
            ModePicker(model: model).padding(.horizontal, 16).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SourceSection(model: model)
                    switch model.mode {
                    case .audio:
                        if !model.takes.isEmpty {
                            Text("Grabaciones").font(.headline)
                            TakesSection(model: model, saved: $saved)
                        }
                    case .video:
                        PreviewSection(model: model)
                        if let file = model.video.last { VideoSection(model: model, file: file) }
                    case .live:
                        PreviewSection(model: model)
                        BroadcastSection(live: model.broadcast)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }
}

struct ModePicker: View {
    let model: RecorderModel

    var body: some View {
        Picker("Modo", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
            Text("Audio").tag(RecorderModel.Mode.audio)
            Text("Video").tag(RecorderModel.Mode.video)
            Text("En vivo").tag(RecorderModel.Mode.live)
        }
        .pickerStyle(.segmented)
        .disabled(model.busy)
    }
}

private struct PanelSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { content }.padding(16)
            }
            .background(Color.panel)
            .foregroundStyle(Color.ink)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The input, both meters and the fine gain controls.
private struct ControlsPanel: View {
    let model: RecorderModel

    var body: some View {
        if model.connection == .on {
            SourceSection(model: model)
        }
        MetersSection(live: model.live)
        VerdictView(status: model.live.status)
        GainStepper(model: model)
        GainSection(model: model)
        Toggle(isOn: Binding(get: { model.limiterEnabled }, set: { model.changeLimiter($0) })) {
            Text("Limitador: evita que la grabación pase de −1 dB")
        }
    }
}

struct VerdictView: View {
    let status: LevelStatus

    var body: some View {
        let color: Color = switch status.kind {
        case .low: .levelAmber
        case .good: .levelGreen
        case .silent, .high: .levelRed
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(status.label).font(.title3.bold()).foregroundStyle(color)
            Text(status.advice).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

struct SourceSection: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.connection == .on {
                HStack {
                    Text(model.sourceLine).fontWeight(.semibold)
                    Spacer()
                    Button("Desconectar") { model.disconnect() }.buttonStyle(.pad()).disabled(model.busy)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.diagnosis.title).fontWeight(.semibold)
                        .foregroundStyle(model.diagnosis.ok ? Color.levelGreen : .ink)
                    Hint(model.diagnosis.advice)
                }
                Button(model.selected.map { "Conectar \($0.name)" } ?? "Conectar entrada") {
                    Task { await model.connect() }
                }
                .buttonStyle(.pad(.primary, fill: true))
                .disabled(model.selected == nil || model.connection == .connecting)
            }
            if let warning = model.warning { Warning(warning) }
            if model.connection != .on {
                if let notice = model.notice { Hint(notice) }
                if model.mode == .live, let message = model.broadcast.message { Hint(message) }
            }
        }
    }
}

private struct MetersSection: View {
    let live: LiveView

    private let wellHeight = 150.0
    private let marks = [0, -6, -12, -24, -40, -60]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            meter("Consola", live.input)
            ZStack(alignment: .top) {
                ForEach(marks, id: \.self) { db in
                    Text(db < 0 ? "−\(-db)" : "0")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(Color.muted)
                        .frame(height: 12)
                        .offset(y: (wellHeight - 12) * (1 - meterPosition(Double(db))))
                }
            }
            .padding(.top, 30)
            .accessibilityHidden(true)
            meter("Grabación", live.output)
        }
    }

    private func meter(_ name: String, _ meter: MeterView) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(name).font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                if meter.clip {
                    Text("Satura").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.well)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.levelRed, in: .rect(cornerRadius: 4))
                }
            }
            .frame(height: 24)
            HStack(spacing: 6) {
                ForEach(0..<2, id: \.self) { i in
                    VStack(spacing: 2) {
                        Bar(level: meter.levels[i], hold: meter.holds[i]).frame(height: wellHeight)
                        Text(i == 0 ? "L" : "R").font(.system(size: 12)).foregroundStyle(Color.muted)
                        Text(dbText(meter.levels[i])).font(.system(size: 13)).monospacedDigit().lineLimit(1)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Bar: View {
    let level: Double
    let hold: Double

    private static let gradient = Gradient(stops: [
        .init(color: .levelRed, location: 0), .init(color: .levelRed, location: 0.15),
        .init(color: .levelAmber, location: 0.15), .init(color: .levelAmber, location: 0.3),
        .init(color: .levelGreen, location: 0.3), .init(color: .levelGreen, location: 1),
    ])

    var body: some View {
        Canvas { context, size in
            // The gradient spans the whole well, so each color stays at its dB value.
            let shading = GraphicsContext.Shading.linearGradient(
                Self.gradient, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)
            )
            var ghost = context
            ghost.opacity = 0.12
            ghost.fill(Path(CGRect(origin: .zero, size: size)), with: shading)
            let height = size.height * meterPosition(linearToDb(level))
            context.fill(Path(CGRect(x: 0, y: size.height - height, width: size.width, height: height)), with: shading)
            let mark = size.height * meterPosition(linearToDb(hold))
            if mark > 0 {
                let y = min(size.height - mark, size.height - 2)
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 2)), with: .color(.ink))
            }
        }
        .background(Color.well)
        .clipShape(.rect(cornerRadius: 4))
    }
}

private struct GainSection: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Slider(value: Binding(get: { model.gainDb }, set: { model.changeGain($0) }), in: gainRange, step: 0.5) {
                Text("Ganancia")
            }
            .accessibilityValue(gainText(model.gainDb))
            if model.gainDb > highGainDb {
                Warning("Con tanta ganancia también sube el ruido. Si podés, subí el nivel en la consola.")
            }
            HStack(spacing: 10) {
                Button("Volver a 0") { model.changeGain(0) }.buttonStyle(.pad(fill: true))
                MeasureButton(model: model)
            }
            Hint(model.autoHint)
            HStack {
                readout("Pico", "\(dbText(model.live.output.levels.max()!)) dB")
                readout("Promedio", "\(dbText(model.live.rms)) dB")
                readout("Limitador", limiterText)
            }
        }
    }

    private var limiterText: String {
        guard model.limiterEnabled else { return "apagado" }
        let reduction = model.live.reductionDb
        return reduction >= 0.05 ? gainText(-reduction) : "0,0 dB"
    }

    private func readout(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.footnote).foregroundStyle(Color.muted)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct GainStepper: View {
    let model: RecorderModel
    /// Tapping the value, when it leads somewhere.
    var onValue: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            step("−", -1, "Bajar 1 dB")
            Button { onValue?() } label: {
                VStack(spacing: 0) {
                    Text("Ganancia").font(.subheadline).foregroundStyle(Color.muted)
                    Text(gainText(model.gainDb)).font(.title2.bold()).monospacedDigit()
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 56)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(onValue != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ganancia")
            .accessibilityValue(gainText(model.gainDb))
            .accessibilityHint(onValue == nil ? "" : "Abre los controles")
            .accessibilityRemoveTraits(onValue == nil ? .isButton : [])
            step("+", 1, "Subir 1 dB")
        }
    }

    private func step(_ sign: String, _ db: Double, _ label: String) -> some View {
        Button { model.changeGain(model.gainDb + db) } label: {
            Text(sign).font(.title).frame(minWidth: 32, minHeight: 56)
        }
        .buttonStyle(.pad())
        .accessibilityLabel(label)
    }
}

struct MeasureButton: View {
    let model: RecorderModel

    var body: some View {
        Button(model.measureLeft.map { "Cancelar (\($0) s)" } ?? "Ajustar nivel") { model.toggleMeasure() }
            .buttonStyle(.pad(.primary, fill: true))
            .disabled(model.connection != .on || model.busy || model.interrupted)
    }
}

private struct PreviewSection: View {
    let model: RecorderModel

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            CameraPreview(session: model.video.camera.session, ready: model.video.cameraReady, front: model.video.front)
                .accessibilityLabel("Vista de la cámara")
            if let problem = model.video.cameraProblem {
                Warning(problem).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Button(model.video.front ? "Cámara trasera" : "Cámara frontal") { model.video.flip() }
                    .buttonStyle(.pad())
                    .disabled(model.recording || !model.video.cameraReady)
                    .padding(8)
            }
        }
        .frame(height: 320)
        .background(Color.well)
        .clipShape(.rect(cornerRadius: 6))
    }
}

private struct VideoSection: View {
    let model: RecorderModel
    let file: VideoFile

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Último video").font(.headline)
            Hint(timeText(file.seconds))
            if let message = model.video.message { Hint(message) }
            HStack(spacing: 8) {
                if !file.inPhotos {
                    Button("Guardar en Fotos") { Task { await model.video.saveLast() } }.buttonStyle(.pad(fill: true))
                }
                ShareLink("Compartir", item: file.url).labelStyle(.titleOnly).buttonStyle(.pad(.primary, fill: true))
            }
            if !file.inPhotos {
                Warning("Compartilo o guardalo en Fotos antes de grabar otro: el próximo video lo reemplaza.")
            }
        }
        .disabled(model.recording || model.video.busy)
    }
}

/// Every take in the app, newest first. The open one can be played, saved, shared or deleted.
private struct TakesSection: View {
    let model: RecorderModel
    @Binding var saved: Take?

    var body: some View {
        Hint(model.takes.isEmpty
            ? "No hay grabaciones en la app."
            : libraryText(count: model.takes.count, bytes: model.takes.reduce(0) { $0 + $1.bytes }))
        ForEach(model.takes, id: \.url) { take in
            let open = take == model.take
            VStack(alignment: .leading, spacing: 10) {
                Button { model.openTake(take) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(take.heading).fontWeight(.semibold).monospacedDigit()
                        if take.title != nil { Hint(take.dateText) }
                        Hint(take.summary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(open ? .isSelected : [])
                if open { OpenTake(model: model, take: take, saved: $saved) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(open ? Color.well : Color.padFill, in: .rect(cornerRadius: 6))
            .disabled(model.recording)
        }
    }
}

private struct OpenTake: View {
    let model: RecorderModel
    let take: Take
    @Binding var saved: Take?
    @State private var exporting = false
    @State private var confirming = false
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Slider(
                    value: Binding(get: { min(model.previewSeconds, take.seconds) }, set: { model.seekPreview($0) }),
                    in: 0...take.seconds
                ) { Text("Posición de la toma") }
                Text(timeText(model.previewSeconds)).font(.subheadline).monospacedDigit()
            }
            HStack(spacing: 8) {
                Button(model.playing ? "Parar" : "Escuchar") { model.togglePreview() }.buttonStyle(.pad(fill: true))
                    .disabled(model.connection == .connecting)
                ShareLink("Compartir", item: take.url).labelStyle(.titleOnly).buttonStyle(.pad(.primary, fill: true))
            }
            HStack(spacing: 8) {
                Button("Cambiar nombre") {
                    name = take.title ?? ""
                    naming = true
                }
                .buttonStyle(.pad(fill: true))
                Button("Guardar") { exporting = true }.buttonStyle(.pad(fill: true))
            }
            Button("Borrar") { confirming = true }.buttonStyle(.pad(fill: true))
            Group {
                if model.previewFailed { Warning("No se pudo reproducir la toma.") }
                if let problem = model.takeProblem { Warning(problem) }
                if saved == take { Hint("Guardada en Archivos.") }
            }
            .lineLimit(nil)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .sheet(isPresented: $exporting) {
            ExportPicker(url: take.url) { saved = take }.ignoresSafeArea()
        }
        .alert("Nombre de la canción", isPresented: $naming) {
            TextField("Nombre", text: $name)
            Button("Aceptar") { model.rename(take, to: name) }.disabled(cleanTitle(name).isEmpty)
            Button("Cancelar", role: .cancel) {}
        }
        .alert("¿Borrar esta grabación?", isPresented: $confirming) {
            Button("Borrar", role: .destructive) { model.deleteTake(take) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("\(take.heading), \(timeText(take.seconds)). No se puede deshacer. "
                + "Las copias que ya guardaste o compartiste no se borran.")
        }
    }
}

struct Hint: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
    }
}

struct Warning: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Color.levelAmber).fixedSize(horizontal: false, vertical: true)
            .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}

/// Copies the take to Files without loading it in memory.
private struct ExportPicker: UIViewControllerRepresentable {
    let url: URL
    let onSaved: () -> Void

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSaved: () -> Void

        init(onSaved: @escaping () -> Void) { self.onSaved = onSaved }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onSaved() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSaved: onSaved) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}

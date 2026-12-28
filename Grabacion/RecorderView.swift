import GrabacionCore
import SwiftUI

struct RecorderView: View {
    let model: RecorderModel
    @State private var showSettings = false
    @State private var exporting = false
    @State private var saved: Take?
    @Environment(\.scenePhase) private var scenePhase

    private var isLive: Bool { model.connection == .on && scenePhase == .active }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Picker("Modo", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                Text("Audio").tag(RecorderModel.Mode.audio)
                Text("Video").tag(RecorderModel.Mode.video)
                Text("En vivo").tag(RecorderModel.Mode.live)
            }
            .pickerStyle(.segmented)
            .disabled(model.busy)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        SourceSection(model: model)
                        if model.mode != .audio {
                            PreviewSection(model: model)
                            MetersSection(live: model.live, compact: true)
                            verdict
                            VideoGainSection(model: model)
                            if model.mode == .live {
                                if !model.broadcast.active { BroadcastSection(live: model.broadcast) }
                            } else if let file = model.video.last {
                                VideoSection(model: model, file: file)
                            }
                        } else {
                            MetersSection(live: model.live)
                            verdict
                            GainSection(model: model)
                            if let take = model.take {
                                TakeSection(model: model, take: take, saved: saved == take) { exporting = true }
                                    .id("take")
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .onChange(of: model.take) {
                    // Not when it is restored at launch, nor when the input was lost.
                    guard model.connection == .on, model.mode == .audio else { return }
                    withAnimation { scroll.scrollTo("take", anchor: .bottom) }
                }
            }
            if model.mode == .live { LiveBar(model: model) } else { TransportBar(model: model) }
        }
        .background(Color.panel)
        .foregroundStyle(Color.ink)
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $exporting) {
            if let take = model.take { ExportPicker(url: take.url) { saved = take }.ignoresSafeArea() }
        }
        .task(id: isLive) {
            while isLive, !Task.isCancelled {
                model.updateMeters()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private var state: (String, Color) {
        if model.broadcast.active { return model.broadcast.headline }
        if model.interrupted { return ("En pausa", .levelAmber) }
        if model.recording { return ("Grabando", .levelRed) }
        return switch model.connection {
        case .on: ("Listo", .levelGreen)
        case .connecting: ("Conectando…", .muted)
        case .off: ("Sin entrada", .muted)
        }
    }

    private var topBar: some View {
        HStack {
            Text("Grabación USB").font(.headline)
            Spacer()
            Text(state.0).font(.subheadline.weight(.semibold)).foregroundStyle(state.1)
            Button("Ajustes") { showSettings = true }.frame(minHeight: 44).padding(.leading, 8)
        }
        .padding(.horizontal, 16)
    }

    private var verdict: some View {
        let status = model.live.status
        let color: Color = switch status.kind {
        case .silent: .muted
        case .low: .levelAmber
        case .good: .levelGreen
        case .high: .levelRed
        }
        return VStack(alignment: .leading, spacing: 2) {
            Text(status.label).font(.title3.bold()).foregroundStyle(color)
            Text(status.advice).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

private struct SourceSection: View {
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
        }
    }
}

private struct MetersSection: View {
    let live: LiveView
    var compact = false

    private var wellHeight: Double { compact ? 56 : 150 }
    /// The short meters have no room for the scale.
    private var marks: [Int] { compact ? [] : [0, -6, -12, -24, -40, -60] }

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

private struct Bar: View {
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
            GainStepper(model: model)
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

private struct GainStepper: View {
    let model: RecorderModel

    var body: some View {
        HStack {
            Button { model.changeGain(model.gainDb - 1) } label: { Text("−").frame(minWidth: 32) }
                .buttonStyle(.pad()).accessibilityLabel("Bajar 1 dB")
            VStack(spacing: 0) {
                Text("Ganancia").font(.subheadline).foregroundStyle(Color.muted)
                Text(gainText(model.gainDb)).font(.title2.bold()).monospacedDigit()
            }
            .frame(maxWidth: .infinity)
            Button { model.changeGain(model.gainDb + 1) } label: { Text("+").frame(minWidth: 32) }
                .buttonStyle(.pad()).accessibilityLabel("Subir 1 dB")
        }
    }
}

private struct MeasureButton: View {
    let model: RecorderModel

    var body: some View {
        Button(model.measureLeft.map { "Cancelar (\($0) s)" } ?? "Ajustar nivel") { model.toggleMeasure() }
            .buttonStyle(.pad(.primary, fill: true))
            .disabled(model.connection != .on || model.busy || model.interrupted)
    }
}

private struct VideoGainSection: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GainStepper(model: model)
            if model.gainDb > highGainDb {
                Warning("Con tanta ganancia también sube el ruido. Si podés, subí el nivel en la consola.")
            }
            MeasureButton(model: model)
            Hint(model.autoHint)
        }
    }
}

private struct PreviewSection: View {
    let model: RecorderModel

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            CameraPreview(session: model.video.camera.session)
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

private struct TakeSection: View {
    let model: RecorderModel
    let take: Take
    let saved: Bool
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Última toma").font(.headline)
            Hint(take.summary)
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
                Button("Guardar", action: onSave).buttonStyle(.pad(fill: true))
                ShareLink("Compartir", item: take.url).labelStyle(.titleOnly).buttonStyle(.pad(.primary, fill: true))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            if model.previewFailed { Warning("No se pudo reproducir la toma.") }
            Hint(saved ? "Guardada en Archivos." : "Guardala o compartila antes de grabar otra: la próxima toma la reemplaza.")
        }
        .disabled(model.recording)
    }
}

private struct TransportBar: View {
    let model: RecorderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(timeText(model.live.recordedSeconds)).font(.title.bold()).monospacedDigit()
                if model.recording {
                    Text("Queda espacio para \(roughTime(model.maxSeconds - model.live.recordedSeconds))")
                        .font(.footnote).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
                if model.recording {
                    Button { model.stopRecording() } label: { Text("Detener").frame(minWidth: 108) }
                        .buttonStyle(.pad())
                } else {
                    Button { model.startRecording() } label: { Text("Grabar").frame(minWidth: 108) }
                        .buttonStyle(.pad(.record))
                        .disabled(
                            model.connection != .on || model.interrupted
                                || model.mode == .video && (!model.video.cameraReady || model.video.busy)
                        )
                }
            }
            Hint(model.recordHint)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.well.ignoresSafeArea(edges: .bottom))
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

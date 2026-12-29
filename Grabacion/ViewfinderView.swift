import GrabacionCore
import SwiftUI

/// The screen while there is something to watch: the picture or the sound, with the controls over it.
struct ViewfinderView: View {
    let model: RecorderModel
    /// The take already exported to Files.
    let saved: Take?
    let open: (Panel) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var notesHeight = 60.0
    @State private var spoken = ""

    private var filming: Bool { model.mode != .audio }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if !wide { header(wide) }
                    HStack(alignment: .top, spacing: 12) {
                        VStack(spacing: 8) {
                            if wide { header(wide) }
                            middle
                        }
                        OutputMeters(live: model.live)
                            .padding(.top, wide ? 8 : 0)
                            .padding(.trailing, 12)
                    }
                    .padding(.bottom, 8)
                    .frame(maxHeight: .infinity)
                }
                .background { backdrop.ignoresSafeArea(edges: [.top, .horizontal]) }
                panel(wide, size: geometry.size)
            }
        }
        .onChange(of: state.text) { AccessibilityNotification.Announcement(state.text).post() }
        .task(id: model.live.status.label) {
            // Only a level that stays is announced: it can flap between two.
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, spoken != model.live.status.label else { return }
            spoken = model.live.status.label
            AccessibilityNotification.Announcement(spoken).post()
        }
    }

    // MARK: - Picture

    private var backdrop: some View {
        ZStack(alignment: .top) {
            if filming {
                Color.well
                // Whole, and never behind the panel: what is seen is what goes out.
                CameraPreview(
                    session: model.video.camera.session,
                    ready: model.video.cameraReady, front: model.video.front
                )
                .accessibilityLabel("Vista de la cámara")
                LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 170)
            } else {
                Color.panel
            }
        }
    }

    @ViewBuilder
    private var middle: some View {
        if !filming {
            Waveform(peaks: model.history)
                .padding(.leading, 16)
                .accessibilityElement()
                .accessibilityLabel(
                    model.recording ? "Últimos 30 segundos grabados" : "Últimos 30 segundos de lo que sale"
                )
        } else if let problem = model.video.cameraProblem {
            Warning(problem).padding(12).background(Color.well.opacity(0.85), in: .rect(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    // MARK: - State and proof

    private var state: (text: String, fill: Color, ink: Color) {
        if model.broadcast.active {
            let headline = model.broadcast.headline
            return headline.1 == .muted
                ? (headline.0, .padFill, .ink) : (headline.0, headline.1, .well)
        }
        if model.interrupted { return ("En pausa", .levelAmber, .well) }
        if model.recording { return ("Grabando", .levelRed, .well) }
        return switch model.connection {
        case .on: ("Listo", .padFill, .ink)
        case .connecting: ("Conectando", .padFill, .ink)
        case .off: ("Sin entrada", .padFill, .ink)
        }
    }

    private func header(_ wide: Bool) -> some View {
        let layout = wide
            ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return HStack(alignment: .top, spacing: 8) {
            layout {
                tally
                HStack(spacing: 8) {
                    icon("gearshape.fill", "Ajustes") { open(.settings) }
                    if filming {
                        icon("arrow.triangle.2.circlepath.camera.fill", model.video.front ? "Cámara trasera" : "Cámara frontal") {
                            model.video.flip()
                        }
                        .disabled(model.recording || !model.video.cameraReady)
                    }
                }
            }
            Spacer(minLength: 0)
            proof.lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.leading, 16)
        .padding(.trailing, wide ? 0 : 14)
        .padding(.top, 8)
        .padding(.bottom, wide ? 0 : 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var tally: some View {
        let state = state
        return HStack(spacing: 8) {
            if model.recording || model.broadcast.active {
                PulsingDot()
            } else if model.connection == .on, !model.interrupted {
                Circle().fill(Color.levelGreen).frame(width: 10, height: 10)
            }
            Text(state.text).fontWeight(.bold)
            if model.broadcast.active {
                if let start = model.broadcast.startedAt {
                    TimelineView(.periodic(from: start, by: 1)) { context in
                        Text(timeText(max(0, context.date.timeIntervalSince(start))))
                    }
                }
            } else if model.recording {
                Text(timeText(model.live.recordedSeconds))
            }
        }
        .font(.title3)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(state.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(state.fill, in: .rect(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func icon(_ name: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18))
                .frame(width: 44, height: 44)
                .background(Color.well.opacity(0.8), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Only what was measured: no line when it is not known.
    private var proofLines: (title: String?, detail: String?, weak: Bool) {
        let room = model.roomSeconds.map { "Lugar para \(roughTime($0))" }
        switch model.mode {
        case .audio:
            return (model.recording ? savedText(bytes: model.live.savedBytes) : nil, room, false)
        case .video:
            return (nil, room, false)
        case .live:
            guard let status = model.broadcast.status, status.state == .live else { return (nil, nil, false) }
            let sent = status.sentBytesPerSecond
            // Nothing leaving is bad news before the queue is long enough to say so.
            let weak = status.weak || sent == 0
            let title = weak ? "Internet floja" : sent == nil ? nil : "Internet bien"
            return (title, sent.map { sendingText(bytesPerSecond: $0) }, weak)
        }
    }

    private var proof: some View {
        let lines = proofLines
        return VStack(alignment: .trailing, spacing: 2) {
            if let title = lines.title {
                Text(title).fontWeight(.bold).foregroundStyle(lines.weak ? Color.levelAmber : .ink)
            }
            if let detail = lines.detail { Text(detail).font(.subheadline) }
        }
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .shadow(color: .black, radius: 2, y: 1)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Panel

    private func panel(_ wide: Bool, size: CGSize) -> some View {
        let tools = wide
            ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        let layout = wide
            ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 20)) : AnyLayout(VStackLayout(spacing: 10))
        return VStack(spacing: 10) {
            if !model.busy {
                tools {
                    ModePicker(model: model).frame(maxWidth: wide ? 260 : nil)
                    shortcuts
                }
            }
            layout {
                // Scrolls only when large text or many warnings do not fit.
                ScrollView {
                    notes.onGeometryChange(for: Double.self) { $0.size.height } action: { notesHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(notesHeight, size.height * (wide ? 0.28 : 0.22)))
                controls(wide, narrow: size.width < 700)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.panel.ignoresSafeArea(edges: [.bottom, .horizontal]))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var shortcuts: some View {
        HStack(spacing: 8) {
            MeasureButton(model: model)
            Button("Controles") { open(.controls) }.buttonStyle(.pad(fill: true))
            switch model.mode {
            case .audio:
                if model.take != nil { Button("Última toma") { open(.take) }.buttonStyle(.pad(fill: true)) }
            case .video:
                if model.video.last != nil { Button("Último video") { open(.video) }.buttonStyle(.pad(fill: true)) }
            case .live:
                Button("Transmisión") { open(.broadcast) }.buttonStyle(.pad(fill: true))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var warnings: [String] {
        var list: [String] = []
        if let warning = model.warning { list.append(warning) }
        let live = model.broadcast
        if live.active {
            if model.connection != .on {
                list.append("Sin consola: se transmite silencio. Conectala de nuevo.")
            } else if model.interrupted {
                list.append("Una llamada u otra app usa el audio: se transmite silencio.")
            }
            if live.hot { list.append("El iPhone está caliente y puede bajar la calidad. Dale aire o usá 720p.") }
            if live.status?.videoStalled == true { list.append("La cámara está frenada: se ve la imagen quieta.") }
            if live.wasAway { list.append("Saliste de la app: mientras tanto la imagen quedó congelada.") }
        } else if model.mode == .live, !live.isEncrypted {
            list.append("Con rtmp:// la clave y el video viajan sin cifrar. Usá rtmps:// si se puede.")
        }
        if model.mode == .video, !model.recording, let file = model.video.last, !file.inPhotos,
           model.video.message != model.notice {
            list.append(model.video.message
                ?? "Compartilo o guardalo en Fotos antes de grabar otro: el próximo video lo reemplaza.")
        }
        return list
    }

    /// How the last recording or broadcast ended, or why it did not start.
    private var outcomes: [String] {
        var list: [String] = []
        if let notice = model.notice { list.append(notice) }
        if model.mode == .live, !model.broadcast.active, let message = model.broadcast.message { list.append(message) }
        return list
    }

    private var hints: [String] {
        var list: [String] = []
        if !model.busy, let measure = model.measureNotice { list.append(measure) }
        switch model.mode {
        case .audio:
            if !model.recording, let take = model.take, take != saved {
                list.append("Guardala o compartila antes de grabar otra: la próxima toma la reemplaza.")
            }
        case .video: break
        case .live:
            if model.broadcast.active {
                if warnings.isEmpty, model.broadcast.status?.weak != true { list.append("Dejá la pantalla prendida y la app adelante.") }
            } else if !model.broadcast.hasSecret {
                list.append("Falta la clave de transmisión.")
            }
        }
        return list
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Only the first lines may fit: what went wrong leads.
            ForEach(outcomes, id: \.self) { Text($0).font(.subheadline.weight(.semibold)) }
            VerdictView(status: model.live.status)
            ForEach(warnings, id: \.self) { Warning($0) }
            ForEach(hints, id: \.self) { Hint($0) }
            if model.gainDb > highGainDb {
                Warning("Con tanta ganancia también sube el ruido. Si podés, subí el nivel en la consola.")
            }
            if model.connection != .on {
                Button(model.selected.map { "Conectar \($0.name)" } ?? "Conectar entrada") {
                    Task { await model.connect() }
                }
                .buttonStyle(.pad(.primary, fill: true))
                .disabled(model.selected == nil || model.connection == .connecting)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func controls(_ wide: Bool, narrow: Bool) -> some View {
        let stacked = typeSize.isAccessibilitySize && narrow
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 16))
        return layout {
            GainStepper(model: model) { open(.controls) }
            mainButton(fill: stacked)
        }
        .frame(maxWidth: wide ? 420 : nil)
        .layoutPriority(1)
    }

    @ViewBuilder
    private func mainButton(fill: Bool) -> some View {
        let label = { (text: String) in
            Text(text).font(.body.bold()).lineLimit(1).fixedSize()
                .frame(minWidth: 84, maxWidth: fill ? .infinity : nil, minHeight: 56)
        }
        if model.mode == .live {
            if model.broadcast.active {
                Button { model.stopBroadcast() } label: { label("Terminar") }.buttonStyle(.pad(.stop))
            } else {
                Button { model.startBroadcast() } label: { label("Transmitir") }
                    .buttonStyle(.pad(.record))
                    .disabled(
                        model.connection != .on || model.interrupted || !model.video.cameraReady
                            || !model.broadcast.hasSecret
                    )
            }
        } else if model.recording {
            Button { model.stopRecording() } label: { label("Detener") }.buttonStyle(.pad(.stop))
        } else {
            Button { model.startRecording() } label: { label("Grabar") }
                .buttonStyle(.pad(.record))
                .disabled(
                    model.connection != .on || model.interrupted
                        || model.mode == .video && (!model.video.cameraReady || model.video.busy)
                )
        }
    }
}

private struct PulsingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .frame(width: 10, height: 10)
            .opacity(dim ? 0.25 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(), value: dim)
            .onAppear { dim = !reduceMotion }
            .accessibilityHidden(true)
    }
}

/// The last 30 s, newest at the right. Red where it went over the good zone.
private struct Waveform: View {
    let peaks: [Float]
    private let slots = 300

    var body: some View {
        Canvas { context, size in
            let bars = min(slots, max(1, Int(size.width / 3)))
            let step = size.width / Double(bars)
            let empty = slots - peaks.count
            for bar in 0..<bars {
                let from = max(0, bar * slots / bars - empty)
                let to = min(peaks.count, (bar + 1) * slots / bars - empty)
                let peak = from < to ? Double(peaks[from..<to].max() ?? 0) : 0
                let db = linearToDb(peak)
                let height = max(2, min(size.height, pow(meterPosition(db), 2.2) * size.height * 1.15))
                let color: Color = isAboveGoodZone(peak) ? .levelRed : db < -55 ? .padFill : .levelGreen
                context.fill(
                    Path(CGRect(x: Double(bar) * step, y: (size.height - height) / 2, width: max(1.5, step * 0.62), height: height)),
                    with: .color(color)
                )
            }
        }
    }
}

/// What goes to the file or the stream, on a well that reads over the camera.
private struct OutputMeters: View {
    let live: LiveView
    private let marks = [0, -6, -12, -24, -40, -60]

    var body: some View {
        let meter = live.output
        let clip = meter.clip || live.input.clip
        VStack(spacing: 8) {
            Text("Sale").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 6) {
                GeometryReader { geometry in
                    ForEach(marks, id: \.self) { db in
                        Text(db < 0 ? "−\(-db)" : "0")
                            .font(.system(size: 12)).monospacedDigit().fixedSize()
                            .position(x: 11, y: geometry.size.height * (1 - meterPosition(Double(db))))
                    }
                }
                .frame(width: 22)
                ForEach(0..<2, id: \.self) { Bar(level: meter.levels[$0], hold: meter.holds[$0]) }
            }
            .padding(.vertical, 6)
            Text("Satura")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(Color.well)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.levelRed, in: .rect(cornerRadius: 4))
                .opacity(clip ? 1 : 0)
        }
        .padding(8)
        .frame(width: 86)
        .background(Color.well.opacity(0.82), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sale, izquierda y derecha")
        .accessibilityValue(
            "\(dbText(meter.levels[0])) dB, \(dbText(meter.levels[1])) dB\(clip ? ", Satura" : "")"
        )
    }
}

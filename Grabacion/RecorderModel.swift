import AVFoundation
import GrabacionCore
import Observation
import UIKit

private let levelDecayDb = 24.0 // per second, meter bars
private let holdDecayDb = 4.0 // per second, peak markers and advice
private let clipHold: TimeInterval = 2
private let connectTimeout: Duration = .seconds(6)
private let recoverAttempts = 10
private let recoverDelay: Duration = .milliseconds(500)

private let autoHintText = "Escucha \(measureSeconds) segundos y elige la ganancia por vos."
private let connectHintText = "Conectá la entrada para habilitar la grabación."
private let readyHintText = "Listo. Ajustá el nivel y grabá."
private let cameraStoppedText = "iOS frenó la cámara (salir de la app, bloquear la pantalla, una llamada u otra app). "
    + "El video quedó hasta ahí."

/// A folder of the app's own, left out of backups.
func privateFolder(_ name: String) -> URL {
    var url = URL.applicationSupportDirectory.appending(path: name, directoryHint: .isDirectory)
    do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    } catch {
        log.error("\(name) folder: \(error)")
    }
    return url
}

func fileStamp() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: .now)
}

/// One meter on screen. Linear values, [left, right].
struct MeterView: Equatable {
    var levels = [0.0, 0.0]
    var holds = [0.0, 0.0]
    var clipUntil: TimeInterval = 0
    var clip = false

    mutating func update(_ peaks: [Double], dt: Double, now: TimeInterval) {
        for i in 0..<2 {
            levels[i] = max(peaks[i], levels[i] * dbToLinear(-levelDecayDb * dt))
            holds[i] = max(peaks[i], holds[i] * dbToLinear(-holdDecayDb * dt))
        }
        if peaks.max()! >= clipLevel { clipUntil = now + clipHold }
        clip = now < clipUntil
    }
}

struct LiveView: Equatable {
    var input = MeterView()
    var output = MeterView()
    var rms = 0.0
    var reductionDb = 0.0
    var status = LevelStatus(.silent, "Sin entrada", "Conectá la consola para ver el nivel.")
    var recordedSeconds = 0.0
    /// Bytes of the current take already in its file.
    var savedBytes = 0
}

@MainActor
@Observable
final class RecorderModel {
    enum Connection { case off, connecting, on }
    enum Mode { case audio, video, live }

    private enum TakeEnd { case user, full, writeError, inputLost }

    private(set) var inputs: [AudioInput] = []
    private(set) var diagnosis = diagnoseUsb(inputs: [], outputs: [])
    private(set) var connection = Connection.off
    private(set) var recording = false
    /// A call, or another app, took the audio. The take stays open.
    private(set) var interrupted = false
    private(set) var sourceLine = ""
    private(set) var warning: String?
    private(set) var autoHint = autoHintText
    private(set) var recordHint = connectHintText
    private(set) var gainDb = 0.0
    private(set) var limiterEnabled = true
    private(set) var measureLeft: Int?
    private(set) var live = LiveView()
    /// Peaks of the last 30 s, oldest first. Apart from `live`: it changes less often.
    private(set) var history: [Float] = []
    private var historyTotal = 0
    /// What fits in the free space while nothing is being recorded; nil when unknown.
    private(set) var idleRoom: Double?
    /// Longest take that fits in the free space, set when it starts.
    private(set) var maxSeconds = 0.0
    /// Every take kept in the app, newest first.
    private(set) var takes: [Take] = []
    /// The one of `takes` that is open in the list: what plays or is deleted.
    private(set) var take: Take?
    /// Why the open take could not be deleted or renamed.
    private(set) var takeProblem: String?
    private(set) var playing = false
    private(set) var previewSeconds = 0.0
    private(set) var previewFailed = false
    var bitDepth = 16
    private(set) var mode = Mode.audio
    let video = VideoModel()
    let broadcast = LiveModel()
    /// A take, a video or a broadcast is on: the input and the mode stay as they are.
    var busy: Bool { recording || broadcast.active }

    /// Input picked by hand; nil means the first USB one.
    private var pickedId: String?
    private var capture: Capture?
    private var player: AVAudioPlayer?
    /// The console that went away during a broadcast: opened again by itself when it is back.
    private var lostInput: AudioInput?
    private var lastReopen: TimeInterval = 0
    private var reconnectAfterPreview = false
    private var recovering = false
    private var lastFrame: TimeInterval = 0
    private let folder = privateFolder("takes")
    private var spaceWatch: Task<Void, Never>?

    /// Seconds of audio or video that still fit; nil when unknown.
    var roomSeconds: Double? {
        guard recording else { return idleRoom }
        return maxSeconds > 0 ? max(0, maxSeconds - live.recordedSeconds) : nil
    }

    /// The level advice and the usual hints need no line of their own.
    var notice: String? { [readyHintText, connectHintText].contains(recordHint) ? nil : recordHint }
    var measureNotice: String? { autoHint == autoHintText ? nil : autoHint }

    /// Never falls back to the phone mic: that one has to be picked by hand.
    var selected: AudioInput? {
        capture?.input ?? inputs.first { $0.id == pickedId } ?? inputs.first { $0.isUsb }
    }

    init() {
        observe()
        refreshInputs()
        broadcast.onEnd = { [weak self] in self?.stopBroadcast() }
        // Listed before any recording can start, so it never touches a file being written.
        let files = savedFiles()
        Task { await restoreAll(files) }
    }

    // MARK: - Input

    func refreshInputs() {
        do {
            // Only a category that records lists the inputs. Leaves an open input alone.
            if capture == nil, player == nil { try Session.prepareToRecord() }
        } catch {
            log.error("category: \(error)")
        }
        let before = Set(inputs.map(\.id))
        inputs = Session.inputs()
        // A console that just appeared wins over a mic picked before.
        let newConsole = inputs.contains { $0.isUsb && !before.contains($0.id) }
        if newConsole || !inputs.contains(where: { $0.id == pickedId }) { pickedId = nil }
        diagnosis = diagnoseUsb(inputs: inputs.filter(\.isUsb).map(\.name), outputs: Session.usbOutputs())
    }

    func select(_ input: AudioInput) {
        guard !busy, connection != .connecting else { return }
        let reconnect = connection == .on
        if reconnect { disconnect() }
        pickedId = input.id
        if reconnect { open() }
    }

    func connect() async {
        guard connection == .off else { return }
        connection = .connecting
        guard await AVAudioApplication.requestRecordPermission() else {
            connection = .off
            warning = "Sin permiso de micrófono iOS no entrega ninguna entrada, ni siquiera la USB. "
                + "Habilitalo en Ajustes › Apps › Grabación USB."
            return
        }
        open()
    }

    private func open() {
        stopPreview(reconnect: false)
        refreshInputs()
        warning = nil
        guard let input = selected else {
            connection = .off
            return
        }
        connection = .connecting
        do {
            let opened = try Capture(input: input, gainDb: gainDb, limiterEnabled: limiterEnabled) { [weak self] event in
                self?.handle(event)
            }
            capture = opened
            lostInput = nil
            if broadcast.active { opened.feed(broadcast.audio(sampleRate: opened.sampleRate)) }
            Task {
                try? await Task.sleep(for: connectTimeout)
                if connection == .connecting, capture === opened {
                    lose("La entrada se abrió, pero no manda audio. Desenchufala y probá de nuevo.")
                }
            }
        } catch {
            log.error("open: \(error)")
            Session.deactivate()
            connection = .off
            warning = error is CaptureError ? error.localizedDescription : "iOS no pudo abrir \(input.name)."
        }
    }

    func disconnect() { close(.user) }

    private func close(_ reason: TakeEnd) {
        recordHint = connectHintText
        if recording {
            if mode == .video {
                finishVideo(reason == .inputLost
                    ? "Se perdió la entrada. El video quedó hasta ahí." : "Video finalizado.")
            } else {
                finishTake(capture?.stopTake(), reason)
            }
        }
        capture?.close()
        capture = nil
        connection = .off
        interrupted = false
        measureLeft = nil
        autoHint = autoHintText
        warning = nil
        live = LiveView()
        history = []
        historyTotal = 0
        refreshInputs()
    }

    private func lose(_ message: String) {
        if broadcast.active { lostInput = capture?.input ?? lostInput }
        close(.inputLost)
        warning = message
    }

    private func handle(_ event: CaptureEvent) {
        switch event {
        case .started: didStart()
        case .measured(let peak): didMeasure(peak)
        case .takeEnded(let take, let full):
            finishTake(take, full ? .full : .writeError)
            // Nobody is there to use the input: release it, and keep the reason on screen.
            if UIApplication.shared.applicationState == .background {
                let reason = recordHint
                disconnect()
                recordHint = reason
            }
        case .wrongInput:
            refreshInputs()
            recover()
        }
    }

    private func didStart() {
        guard let capture else { return }
        connection = .on
        let format = WavFormat(sampleRate: Int(capture.sampleRate), channels: capture.channels, bitDepth: bitDepth)
        sourceLine = "\(capture.input.name), \(format.channelsText), \(format.rateText)"
        recordHint = readyHintText
        warning = sourceWarning
    }

    private var sourceWarning: String? {
        guard let input = capture?.input, !input.isUsb else { return nil }
        return "Estás usando \(input.name), no la consola USB."
    }

    // MARK: - System events

    private func observe() {
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (RecorderModel, UInt?) -> Void) {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                let interruption = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                // Never inside the notification: closing an engine there can deadlock.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if let self { action(self, interruption) }
                    }
                }
            }
        }
        on(AVAudioSession.routeChangeNotification) { model, _ in
            model.refreshInputs()
            model.recover()
            model.reopenLost()
        }
        on(.AVAudioEngineConfigurationChange) { model, _ in
            model.refreshInputs()
            model.recover()
        }
        on(AVAudioSession.interruptionNotification) { model, type in
            if type == AVAudioSession.InterruptionType.began.rawValue {
                model.interrupt()
            } else {
                model.resumeAfterInterruption()
            }
        }
        on(AVAudioSession.mediaServicesWereResetNotification) { model, _ in
            if model.capture != nil { model.lose("iOS reinició el sistema de audio. Conectá de nuevo.") }
        }
        on(UIApplication.didBecomeActiveNotification) { model, _ in
            model.refreshInputs()
            model.resumeAfterInterruption()
            model.reopenLost()
            model.broadcast.cameBack()
            if model.mode != .audio { Task { await model.video.startCamera() } }
        }
        on(AVCaptureSession.wasInterruptedNotification) { model, _ in model.finishVideo(cameraStoppedText) }
        on(AVCaptureSession.runtimeErrorNotification) { model, _ in
            model.finishVideo("Falló la cámara. El video quedó hasta ahí.")
            if model.mode != .audio, UIApplication.shared.applicationState != .background {
                Task { await model.video.startCamera() }
            }
        }
        on(UIApplication.didEnterBackgroundNotification) { model, _ in model.enterBackground() }
    }

    private func reopenLost() {
        guard broadcast.active, connection == .off, let lostInput,
              let back = inputs.first(where: { $0.id == lostInput.id || lostInput.isUsb && $0.isUsb })
        else { return }
        // A failed attempt changes the route too: without a pause this would loop.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastReopen > 3 else { return }
        lastReopen = now
        pickedId = back.id
        open()
    }

    /// iOS stops the engine when the hardware changes. Goes on with the same input or closes it.
    private func recover() {
        guard let capture, !interrupted else { return }
        guard inputs.contains(where: { $0.id == capture.input.id }) else {
            return lose("Se desconectó \(capture.input.name).")
        }
        if recovering || isHealthy(capture) { return }
        recovering = true
        Task {
            await retry(capture)
            recovering = false
            recover() // another capture may have needed it meanwhile
        }
    }

    private func isHealthy(_ capture: Capture) -> Bool {
        capture.isRunning && Session.isRouted(to: capture.input)
    }

    /// The route can take a moment to settle, so one failure does not end the take.
    private func retry(_ current: Capture) async {
        for _ in 0..<recoverAttempts {
            // Closed, or paused by a call, meanwhile.
            guard capture === current, !interrupted else { return }
            do {
                try current.resume()
            } catch {
                log.error("recover: \(error)")
            }
            try? await Task.sleep(for: recoverDelay)
            if capture !== current || interrupted || isHealthy(current) { return }
        }
        let name = current.input.name
        lose(connection == .connecting
            ? "iOS no abrió \(name). No se usa otra entrada en su lugar."
            : "Se perdió \(name). Conectala de nuevo.")
    }

    private let busyWarning = "Una llamada u otra app está usando el audio."

    private func interrupt() {
        stopPreview(reconnect: false)
        guard capture != nil else { return }
        cancelMeasure()
        finishVideo("Una llamada u otra app usó el audio. El video quedó hasta ahí.")
        interrupted = true
        warning = recording && !broadcast.active
            ? "Una llamada u otra app pausó la grabación. Sigue en la misma toma cuando termine."
            : busyWarning
    }

    private func resumeAfterInterruption() {
        guard interrupted, let capture else { return }
        guard inputs.contains(where: { $0.id == capture.input.id }) else {
            return lose("Se desconectó \(capture.input.name).")
        }
        do {
            try capture.resume()
            interrupted = false
            warning = sourceWarning
        } catch {
            // The call may go on, or iOS wants the app on screen: tried again when it comes back.
            log.error("resume: \(error)")
            if recording { warning = "La grabación está en pausa. Abrí la app para seguir en la misma toma." }
        }
    }

    /// A take goes on in the background. Without one, the input is released.
    private func enterBackground() {
        stopPreview(reconnect: false)
        finishVideo(cameraStoppedText)
        video.stopCamera()
        broadcast.leftTheScreen()
        if capture != nil, !busy { disconnect() }
    }

    // MARK: - Gain

    func changeGain(_ db: Double) {
        cancelMeasure()
        let gain = clampGain(db)
        gainDb = gain
        capture?.withChain { $0.gainDb = gain }
        // The held output peak belongs to the previous gain.
        live.output.holds = [0, 0]
    }

    func changeLimiter(_ enabled: Bool) {
        limiterEnabled = enabled
        capture?.withChain { $0.limiterEnabled = enabled }
    }

    func toggleMeasure() {
        if measureLeft != nil { return cancelMeasure() }
        guard connection == .on, !busy, !interrupted else { return }
        capture?.withChain { $0.startMeasure() }
        measureLeft = measureSeconds
        autoHint = "Escuchando. Tocá la parte más fuerte."
    }

    private func cancelMeasure() {
        guard measureLeft != nil else { return }
        capture?.withChain { $0.cancelMeasure() }
        measureLeft = nil
        autoHint = "Medición cancelada."
    }

    private func didMeasure(_ peak: Double) {
        guard measureLeft != nil else { return } // canceled meanwhile
        measureLeft = nil
        guard let gain = autoGain(peak: peak) else {
            autoHint = "No llegó señal. Revisá la salida USB de la consola y probá de nuevo."
            return
        }
        changeGain(gain)
        autoHint = peak >= clipLevel
            ? "La consola saturó durante la medición. Bajala ahí y medí de nuevo."
            : "Ganancia ajustada a \(gainText(gain))."
    }

    // MARK: - Meters

    /// Called many times per second while an input is open and the app is on screen.
    func updateMeters() {
        guard connection == .on, let capture else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.1, now - lastFrame)
        lastFrame = now
        let seen = historyTotal
        let (readings, measuring, total, peaks) = capture.withChain {
            ($0.drain(), $0.measureSecondsLeft, $0.history.total, $0.history.total == seen ? nil : $0.history.peaks)
        }
        if let peaks {
            history = peaks
            historyTotal = total
        }
        // A finished measurement stays on screen until didMeasure reports it.
        if let measuring, measureLeft != nil, measuring != measureLeft { measureLeft = measuring }
        var next = live
        next.input.update(readings.input, dt: dt, now: now)
        next.output.update(readings.output, dt: dt, now: now)
        next.rms = max(readings.rms, live.rms * dbToLinear(-levelDecayDb * dt))
        next.reductionDb = max(readings.reductionDb, live.reductionDb - levelDecayDb * dt)
        next.status = levelStatus(
            inputDb: linearToDb(next.input.holds.max()!), outputDb: linearToDb(next.output.holds.max()!),
            inputClip: next.input.clip, outputClip: next.output.clip
        )
        if recording {
            next.recordedSeconds = mode == .video ? video.elapsed : Double(capture.framesRecorded) / capture.sampleRate
            next.savedBytes = capture.bytesRecorded
        }
        live = next
    }

    // MARK: - Recording

    func startRecording() {
        guard let capture, connection == .on, !busy, !interrupted, mode != .live else { return }
        cancelMeasure()
        if mode == .video { return startVideo(capture) }
        let url = newTakeURL(in: folder, stamp: fileStamp())
        do {
            try capture.startTake(url, bitDepth: bitDepth)
        } catch {
            log.error("start take: \(error)")
            recordHint = "No se pudo crear el archivo. Revisá el espacio libre del iPhone."
            return
        }
        let format = WavFormat(sampleRate: Int(capture.sampleRate), channels: capture.channels, bitDepth: bitDepth)
        let frames = min(format.maxFrames, freeBytes().map { $0 / format.bytesPerFrame } ?? format.maxFrames)
        maxSeconds = Double(frames) / capture.sampleRate
        live.recordedSeconds = 0
        live.savedBytes = 0
        recording = true
        UIApplication.shared.isIdleTimerDisabled = true
        recordHint = "Grabando \(bitDepth)-bit, \(format.rateText), \(format.channelsText)"
    }

    private func freeBytes() -> Int? {
        // A new URL each time: it caches what it read.
        let url = URL(filePath: folder.path)
        let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return free.map { Int($0) }
    }

    func updateRoom() {
        if mode == .video {
            idleRoom = video.secondsLeft()
        } else if let capture, connection == .on {
            let format = WavFormat(sampleRate: Int(capture.sampleRate), channels: capture.channels, bitDepth: bitDepth)
            idleRoom = freeBytes().map { Double(min(format.maxFrames, $0 / format.bytesPerFrame)) / capture.sampleRate }
        } else {
            idleRoom = nil
        }
    }

    func stopRecording() {
        guard recording else { return }
        if mode == .video { return finishVideo("Video finalizado.") }
        finishTake(capture?.stopTake(), .user)
        if interrupted { warning = busyWarning }
    }

    private func finishTake(_ finished: Take?, _ reason: TakeEnd) {
        // Both the audio thread and the user can end the same take.
        guard recording else { return }
        recording = false
        UIApplication.shared.isIdleTimerDisabled = false
        guard let finished else {
            recordHint = "No se pudo guardar la toma. Revisá el espacio libre del iPhone."
            return
        }
        guard finished.frames > 0 else {
            remove(finished.url)
            recordHint = "La toma quedó vacía y no se guardó."
            return
        }
        takes.insert(finished, at: 0)
        take = finished
        previewFailed = false
        takeProblem = nil
        previewSeconds = 0
        live.recordedSeconds = finished.seconds
        recordHint = switch reason {
        case .user: "Toma finalizada."
        case .full: "Se llegó a los 4 GB que admite un archivo WAV y se cerró la toma."
        case .writeError: "No se pudo seguir escribiendo. Revisá el espacio libre del iPhone."
        case .inputLost: "Se perdió la entrada. La toma quedó hasta ahí."
        }
    }

    // MARK: - Video

    func setMode(_ next: Mode) {
        guard next != mode, !busy else { return }
        stopPreview(reconnect: true)
        mode = next
        live.recordedSeconds = 0
        recordHint = connection == .on ? readyHintText : connectHintText
        if next != .audio {
            Task { await video.startCamera() }
        } else {
            video.stopCamera()
        }
    }

    private func startVideo(_ capture: Capture) {
        let recorder = video.start(sampleRate: capture.sampleRate, channels: capture.channels) { [weak self] in
            self?.finishVideo("No se pudo seguir escribiendo. Revisá el espacio libre del iPhone.")
        }
        guard let recorder else {
            recordHint = "No se pudo empezar el video. Revisá la cámara y el espacio libre del iPhone."
            return
        }
        capture.feed(recorder)
        maxSeconds = video.secondsLeft() ?? 0
        live.recordedSeconds = 0
        recording = true
        UIApplication.shared.isIdleTimerDisabled = true
        recordHint = "Grabando video. Dejá la pantalla prendida y la app adelante."
        spaceWatch = Task {
            while !Task.isCancelled {
                if let left = video.secondsLeft() {
                    if left <= 0 { return finishVideo("Queda poco espacio en el iPhone. El video quedó hasta ahí.") }
                    maxSeconds = live.recordedSeconds + left
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Ends the video being recorded, if any.
    private func finishVideo(_ reason: String) {
        guard recording, mode == .video else { return }
        recording = false
        spaceWatch?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        recordHint = reason
        let fed = capture
        // The audio stays connected until the video is closed, so its end is not cut short.
        video.finish(reason, closed: { fed?.feed(nil) }, done: { [weak self] result in self?.recordHint = result })
    }

    // MARK: - Live

    func startBroadcast() {
        guard let capture, connection == .on, mode == .live, !busy, !interrupted, video.cameraReady else { return }
        cancelMeasure()
        guard broadcast.start(camera: video.camera) else { return }
        capture.feed(broadcast.audio(sampleRate: capture.sampleRate))
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// Also when the broadcast ended by itself.
    func stopBroadcast() {
        guard broadcast.active else { return }
        capture?.feed(nil)
        video.camera.stopBroadcast()
        broadcast.stop()
        lostInput = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: - Takes

    private func savedFiles() -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            log.error("list takes: \(error)")
            return []
        }
    }

    @discardableResult
    private func remove(_ url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            log.error("remove take: \(error)")
        }
        return !FileManager.default.fileExists(atPath: url.path)
    }

    /// The takes survive iOS closing the app, even while recording.
    private func restoreAll(_ files: [URL]) async {
        let restored = await Task.detached {
            restoreTakes(files) { url, error in log.error("restore \(url.lastPathComponent): \(error)") }
        }.value
        takes += restored // one finished meanwhile is newer
        if take == nil, !recording { take = takes.first }
    }

    func openTake(_ next: Take) {
        guard !recording, next != take else { return }
        closeOpenTake()
        take = next
    }

    func rename(_ target: Take, to title: String) {
        guard !recording, target == take, let index = takes.firstIndex(of: target) else { return }
        do {
            let renamed = try renameTake(target, to: title)
            takes[index] = renamed
            take = renamed
            takeProblem = nil
        } catch {
            log.error("rename take: \(error)")
            takeProblem = "No se pudo cambiar el nombre."
        }
    }

    /// Deletes the take for good.
    func deleteTake(_ target: Take) {
        guard !recording, target == take else { return }
        stopPreview(reconnect: true)
        guard remove(target.url) else {
            takeProblem = "No se pudo borrar la grabación."
            return
        }
        takes.removeAll { $0 == target }
        closeOpenTake()
        updateRoom()
    }

    private func closeOpenTake() {
        stopPreview(reconnect: true)
        take = nil
        previewSeconds = 0
        previewFailed = false
        takeProblem = nil
    }

    func seekPreview(_ seconds: Double) {
        previewSeconds = seconds
        player?.currentTime = seconds
    }

    func togglePreview() {
        if playing { return stopPreview(reconnect: true) }
        guard let take, !recording, connection != .connecting else { return }
        previewFailed = false
        // With the console plugged in, iOS uses it for input and output at once. Playing on the
        // phone needs the input closed; it is opened again afterwards.
        let reconnect = connection == .on
        if reconnect { disconnect() }
        do {
            let session = Session.shared
            try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothA2DP])
            try session.setActive(true)
            let headphones: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE]
            if !session.currentRoute.outputs.contains(where: { headphones.contains($0.portType) }) {
                try session.overrideOutputAudioPort(.speaker)
            }
            let next = try AVAudioPlayer(contentsOf: take.url)
            next.currentTime = previewSeconds
            guard next.play() else { throw CocoaError(.fileReadCorruptFile) }
            player = next
            playing = true
            reconnectAfterPreview = reconnect
            Task { await followPreview(next) }
        } catch {
            log.error("preview: \(error)")
            Session.deactivate()
            if reconnect { open() }
            previewFailed = true
        }
    }

    private func followPreview(_ current: AVAudioPlayer) async {
        while player === current {
            guard current.isPlaying else {
                previewSeconds = 0
                return stopPreview(reconnect: true)
            }
            previewSeconds = current.currentTime
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func stopPreview(reconnect: Bool) {
        guard player != nil else { return }
        player?.stop()
        player = nil
        playing = false
        do {
            try Session.shared.overrideOutputAudioPort(.none)
        } catch {
            log.error("end preview: \(error)")
        }
        Session.deactivate()
        refreshInputs()
        if reconnect, reconnectAfterPreview { open() }
        reconnectAfterPreview = false
    }
}

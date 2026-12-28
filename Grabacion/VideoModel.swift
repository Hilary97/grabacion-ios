import AVFoundation
import GrabacionCore
import Observation
import Photos
import UIKit

/// Recording stops before the disk is full: saving to Photos needs room too.
private let reserveBytes = 500_000_000
private let assumedVideoBitRate = 12_000_000
private let savedVideoDefault = "savedVideo"

struct VideoFile: Equatable {
    let url: URL
    let seconds: Double
    var inPhotos: Bool
}

/// The camera, the video being written and the last one.
@MainActor
@Observable
final class VideoModel {
    private(set) var cameraReady = false
    private(set) var cameraProblem: String?
    private(set) var front = false
    private(set) var last: VideoFile?
    /// Closing or saving a video: no new one until it ends.
    private(set) var busy = false
    private(set) var message: String?

    let camera = Camera()
    private var wanted = false
    private var recorder: VideoRecorder?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var startedAt: TimeInterval = 0
    private let folder = privateFolder("videos")

    init() {
        let files = newestFirst(savedFiles())
        Task { await restore(files) }
    }

    // MARK: - Camera

    func startCamera() async {
        wanted = true
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            cameraReady = false
            cameraProblem = "Sin permiso de cámara. Habilitalo en Ajustes › Apps › Grabación USB."
            return
        }
        // Asked now: the dialog cannot show once the video ends with the app in the background.
        _ = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard wanted else { return }
        let ready = await camera.start(front: front)
        guard wanted else { return }
        cameraReady = ready
        cameraProblem = ready ? nil : "No se pudo abrir la cámara."
    }

    func stopCamera() {
        wanted = false
        cameraReady = false
        camera.stop()
    }

    func flip() {
        front.toggle()
        cameraReady = false
        Task { await startCamera() }
    }

    // MARK: - Recording

    var elapsed: Double { ProcessInfo.processInfo.systemUptime - startedAt }

    /// Seconds that fit in the free space.
    func secondsLeft() -> Double? {
        // A new URL each time: it caches what it read.
        let url = URL(filePath: folder.path)
        guard let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage else { return nil }
        return Double(max(0, Int(free) - reserveBytes)) / Double((assumedVideoBitRate + 256_000) / 8)
    }

    /// Returns the recorder the audio has to go to, or nil when the video could not start.
    func start(sampleRate: Double, channels: Int, onFailure: @escaping @MainActor () -> Void) -> VideoRecorder? {
        guard !busy, recorder == nil, cameraReady, let setup = camera.setup() else { return nil }
        let url = newTakeURL(in: folder, stamp: fileStamp(), type: "mov")
        do {
            let next = try VideoRecorder(
                url: url, videoSettings: setup.videoSettings, transform: setup.transform,
                sampleRate: sampleRate, channels: channels, clock: setup.clock,
                onFailure: { DispatchQueue.main.async { MainActor.assumeIsolated { onFailure() } } }
            )
            recorder = next
            // Before leaving the app: iOS fails a file still open when it goes to the background.
            holdBackground()
            message = nil
            startedAt = ProcessInfo.processInfo.systemUptime
            camera.record(to: next)
            return next
        } catch {
            log.error("start video: \(error)")
            return nil
        }
    }

    /// Closes the video and saves it to Photos. `reason` says why it ended.
    func finish(
        _ reason: String, closed: @escaping @MainActor () -> Void, done: @escaping @MainActor (String) -> Void
    ) {
        guard let recorder else { return }
        self.recorder = nil
        busy = true
        // In the background the input is already closed: no more audio to wait for.
        let waitForAudio = UIApplication.shared.applicationState != .background
        Task {
            let wrote = await recorder.finish(waitForAudio: waitForAudio)
            camera.record(to: nil)
            closed()
            await keep(recorder.url, wrote: wrote, reason: reason)
            busy = false
            done(message ?? reason)
            releaseBackground()
        }
    }

    private func holdBackground() {
        releaseBackground()
        // Without ending it when the time is up, iOS kills the app. The video stays in the app.
        background = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.releaseBackground() }
        }
    }

    private func releaseBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func keep(_ url: URL, wrote: Bool, reason: String) async {
        guard wrote else {
            remove(url)
            message = "\(reason) El video quedó vacío y no se guardó."
            return
        }
        let seconds = await duration(url)
        guard seconds > 0 else {
            message = "\(reason) No se pudo cerrar el video. Revisá el espacio libre del iPhone."
            return
        }
        // Like the audio takes, only the last one is kept.
        for old in savedFiles() where old.lastPathComponent != url.lastPathComponent { remove(old) }
        last = VideoFile(url: url, seconds: seconds, inPhotos: false)
        await save(reason)
    }

    // MARK: - Last video

    func saveLast() async {
        guard !busy else { return }
        busy = true
        await save("")
        busy = false
    }

    private func save(_ reason: String) async {
        guard let video = last else { return }
        let prefix = reason.isEmpty ? "" : "\(reason) "
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            message = prefix + "Sin permiso para Fotos: el video quedó en la app. Compartilo, o habilitá Fotos en Ajustes."
            return
        }
        do {
            try await addToPhotos(video.url)
            last?.inPhotos = true
            UserDefaults.standard.set(video.url.lastPathComponent, forKey: savedVideoDefault)
            message = prefix + "Guardado en Fotos."
        } catch {
            log.error("save video: \(error)")
            message = prefix + "No se pudo guardar en Fotos: el video quedó en la app. Compartilo desde acá."
        }
    }

    private func restore(_ files: [URL]) async {
        for url in files {
            let seconds = await duration(url)
            guard seconds > 0 else { continue }
            guard last == nil, recorder == nil else { return }
            let inPhotos = UserDefaults.standard.string(forKey: savedVideoDefault) == url.lastPathComponent
            last = VideoFile(url: url, seconds: seconds, inPhotos: inPhotos)
            if !inPhotos { message = "Hay un video sin guardar en Fotos." }
            return
        }
    }

    private func duration(_ url: URL) async -> Double {
        do {
            return try await AVURLAsset(url: url).load(.duration).seconds
        } catch {
            log.error("read video: \(error)")
            return 0
        }
    }

    private func savedFiles() -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        } catch {
            log.error("list videos: \(error)")
            return []
        }
    }

    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            log.error("remove video: \(error)")
        }
    }
}

/// Outside the main actor: Photos runs the change block on its own queue.
private func addToPhotos(_ url: URL) async throws {
    try await PHPhotoLibrary.shared().performChanges {
        PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
    }
}

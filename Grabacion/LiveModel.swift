import AVFoundation
import GrabacionCore
import Observation
import Security
import SwiftUI

private let serverDefault = "liveServer"
private let qualityDefault = "liveQuality"
private let facebookServer = "rtmps://live-api-s.facebook.com:443/rtmp/"
private let restreamServer = "rtmps://live.restream.io:1937/live/"
private let beaconPeriod: Duration = .seconds(2)

/// A file that grows while on air. tools/refresh-signing.sh looks for growing files so as not to
/// install, which closes the app, in the middle of a broadcast.
private enum Beacon {
    private static let url = privateFolder("live").appending(path: "on-air")

    static func grow() {
        do {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0]))
        } catch {
            // The first time there is no file yet.
            FileManager.default.createFile(atPath: url.path, contents: Data([0]))
        }
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }
}

enum LiveQuality: String, CaseIterable {
    case hd, fullHd

    var label: String { self == .hd ? "720p · 3 Mbps" : "1080p · 5 Mbps" }
    var bitRate: Int { self == .hd ? 3_000_000 : 5_000_000 }
    var sides: (long: Int, short: Int) { self == .hd ? (1280, 720) : (1920, 1080) }
}

/// The processed audio of one input, on its way to the broadcast.
struct LiveAudio: AudioSink {
    let streamer: LiveStreamer
    let sampleRate: Double

    func appendAudio(_ block: Block, hostTime: UInt64?) {
        streamer.appendAudio(block, sampleRate: sampleRate, hostTime: hostTime)
    }
}

/// The stream secret, only in this device's Keychain.
private enum SecretStore {
    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.hilary.grabacion.live", kSecAttrAccount: "stream"]
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &found) == errSecSuccess, let data = found as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ secret: String) -> Bool {
        delete()
        var item = query
        item[kSecValueData] = Data(secret.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

/// The broadcast as the screen sees it, and what it needs to start.
@MainActor
@Observable
final class LiveModel {
    private(set) var active = false
    private(set) var status: LiveStatus?
    /// Since it first went on air.
    private(set) var startedAt: Date?
    private(set) var hasSecret = SecretStore.read() != nil
    /// Why the last one ended, or why it did not start.
    private(set) var message: String?
    private(set) var wasAway = false
    /// The iPhone is hot: iOS will soon slow down the camera and the encoder.
    private(set) var hot = false

    var server = UserDefaults.standard.string(forKey: serverDefault) ?? facebookServer {
        didSet {
            // A full address carries the secret, which never goes outside the Keychain.
            if splitPasted(server).secret.isEmpty { UserDefaults.standard.set(server, forKey: serverDefault) }
        }
    }
    var quality = UserDefaults.standard.string(forKey: qualityDefault).flatMap(LiveQuality.init) ?? .hd {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: qualityDefault) }
    }

    var onEnd: () -> Void = {}
    private var streamer: LiveStreamer?
    /// Tells the reports of one broadcast from those of the previous one.
    private var generation = 0

    var headline: (String, Color) {
        switch status?.state {
        case .live: ("En vivo", .levelRed)
        case .reconnecting: ("Reconectando…", .levelAmber)
        default: ("Conectando…", .muted)
        }
    }

    /// A full address fills the server too.
    func keep(_ pasted: String) {
        let parts = splitPasted(pasted)
        if let address = parts.server, isStreamServer(address) { server = address }
        guard !parts.secret.isEmpty else { return }
        hasSecret = SecretStore.save(parts.secret)
        message = hasSecret ? nil : "No se pudo guardar la clave en este iPhone."
    }

    var isFacebook: Bool { server == facebookServer }
    var isEncrypted: Bool { server.lowercased().hasPrefix("rtmps://") }

    var isRestream: Bool { server == restreamServer || server + "/" == restreamServer }

    func useFacebook() { server = facebookServer }

    func useRestream() { server = restreamServer }

    /// Moves to the Keychain a secret typed or pasted as part of the server.
    func tidyServer() {
        // Without a valid address the text is a mistyped server, not a secret: it must not replace the saved one.
        let parts = splitPasted(server)
        guard let address = parts.server, isStreamServer(address), !parts.secret.isEmpty else { return }
        keep(server)
    }

    func forgetSecret() {
        SecretStore.delete()
        hasSecret = false
    }

    /// False, with `message`, when it cannot start.
    func start(camera: Camera) -> Bool {
        guard !active else { return false }
        tidyServer()
        let address = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isStreamServer(address) else {
            message = "La dirección del servidor no es válida. Empieza con rtmps://"
            return false
        }
        guard let secret = SecretStore.read() else {
            message = "Falta la clave de transmisión."
            return false
        }
        guard let angle = camera.uprightAngle() else {
            message = "La cámara todavía no está lista."
            return false
        }
        let (long, short) = quality.sides
        let vertical = Int(angle) % 180 == 90
        let settings = LiveSettings(
            server: address, secret: secret, width: vertical ? short : long, height: vertical ? long : short,
            videoBitRate: quality.bitRate
        )
        generation += 1
        let current = generation
        let next = LiveStreamer(settings: settings) { [weak self] status in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(status, of: current) } }
        }
        streamer = next
        active = true
        status = LiveStatus()
        startedAt = nil
        message = nil
        wasAway = false
        camera.startBroadcast(angle: angle) { next.appendVideo($0) }
        Task { await next.begin() }
        Task {
            while active, current == generation {
                Beacon.grow()
                hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                try? await Task.sleep(for: beaconPeriod)
            }
        }
        return true
    }

    func audio(sampleRate: Double) -> LiveAudio? {
        streamer.map { LiveAudio(streamer: $0, sampleRate: sampleRate) }
    }

    func stop() {
        guard let old = streamer else { return }
        streamer = nil
        active = false
        status = nil
        Beacon.remove()
        if message == nil { message = "Transmisión terminada." }
        Task { await old.stop() }
    }

    func leftTheScreen() {
        if active { wasAway = true }
    }

    func cameBack() {
        guard let streamer else { return }
        Task { await streamer.foreground() }
    }

    private func receive(_ next: LiveStatus, of broadcast: Int) {
        guard active, broadcast == generation else { return }
        status = next
        switch next.state {
        case .live: if startedAt == nil { startedAt = .now }
        case .ended(let reason), .failed(let reason):
            message = reason
            onEnd()
        case .connecting, .reconnecting: break
        }
    }
}

import AVFoundation
import MediaPlayer
import Observation

struct Track: Hashable {
    let url: URL
    let title: String
}

@Observable @MainActor
final class AudioPlayerService {
    static let shared = AudioPlayerService()

    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var commandsConfigured = false

    // MARK: Public controls

    func prepareSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    func play(tracks: [Track], startAt: Int) {
        guard !tracks.isEmpty else { return }
        prepareSession()
        configureCommands()
        queue = tracks
        index = max(0, min(startAt, tracks.count - 1))
        load()
    }

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        guard current != nil else { return }
        player.play(); isPlaying = true; updateNowPlaying()
    }

    func pause() {
        player.pause(); isPlaying = false; updateNowPlaying()
    }

    func next() {
        if index + 1 < queue.count { index += 1; load() } else { pause(); seek(to: 0) }
    }

    func previous() {
        if elapsed > 3 || index == 0 { seek(to: 0) } else { index -= 1; load() }
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        elapsed = seconds
        updateNowPlaying()
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []; index = 0; isPlaying = false; elapsed = 0; duration = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: Internals

    private func load() {
        guard let track = current else { return }
        let item = AVPlayerItem(url: track.url)
        player.replaceCurrentItem(with: item)
        observeEnd(of: item)
        observeTime()
        elapsed = 0; duration = 0
        player.play(); isPlaying = true
        updateNowPlaying()
        Task {
            if let d = try? await item.asset.load(.duration), d.isNumeric {
                duration = d.seconds
                updateNowPlaying()
            }
        }
    }

    private func observeEnd(of item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.next() }
        }
    }

    private func observeTime() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in
                guard let self, seconds.isFinite else { return }
                self.elapsed = seconds
            }
        }
    }

    private func updateNowPlaying() {
        guard let track = current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
    }

    private func configureCommands() {
        guard !commandsConfigured else { return }
        commandsConfigured = true
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }; return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }; return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlay() }; return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }; return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }; return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent {
                let position = e.positionTime
                Task { @MainActor in self?.seek(to: position) }
            }
            return .success
        }
    }
}

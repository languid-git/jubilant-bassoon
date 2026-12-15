import SwiftUI

struct TransfersOverlay: View {
    @Environment(TransferManager.self) private var transfers

    var body: some View {
        VStack(spacing: 8) {
            ForEach(transfers.jobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(job.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Spacer()
                        if job.state == .failed {
                            Button { transfers.dismiss(job) } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                        }
                    }
                    switch job.state {
                    case .running, .done:
                        ProgressView(value: job.progress)
                    case .failed:
                        Text(job.message ?? "Transfer failed").font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal)
        .animation(.default, value: transfers.jobs.count)
    }
}

struct MiniPlayerView: View {
    @Environment(AudioPlayerService.self) private var player

    var body: some View {
        if let track = player.current {
            VStack(spacing: 6) {
                ProgressView(value: player.elapsed, total: max(player.duration, 1))
                HStack(spacing: 18) {
                    Image(systemName: "music.note")
                    Text(track.title).lineLimit(1)
                    Spacer()
                    Button { player.previous() } label: { Image(systemName: "backward.fill") }
                    Button { player.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    }
                    Button { player.next() } label: { Image(systemName: "forward.fill") }
                    Button { player.stop() } label: { Image(systemName: "xmark") }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial)
        }
    }
}

import SwiftUI

/// The queue while KKaraoke follows Spotify: laid out like the room's own queue, but it is Spotify's. Spotify chooses the
/// songs, so there is nothing to order here; the green border around the card says whose queue it is.
struct SpotifyPanel: View {
  @Environment(RoomModel.self) private var room
  @Environment(SpotifyTakeover.self) private var spotify
  var onClose: () -> Void = {}

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Queue").font(.system(size: 18, weight: .semibold))
        Spacer()
        Button { spotify.skip() } label: { LucideIcon("skip-forward", size: 16) }
          .buttonStyle(WebIconButtonStyle()).help("Next song").accessibilityLabel("Next song")
        Button(action: onClose) { LucideIcon("x", size: 16) }
          .buttonStyle(WebIconButtonStyle()).help("Hide queue").accessibilityLabel("Hide queue")
      }
      .padding(.leading, 20).padding(.trailing, 12).padding(.top, 12).padding(.bottom, 4)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text("NOW PLAYING").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.bottom, 4)
          Group {
            if let current = room.currentTrack {
              QueueRow(track: current, current: true)
            } else if let now = spotify.now {
              SpotifyNowRow(now: now)
            } else {
              HStack(spacing: 12) {
                LucideIcon("music").foregroundStyle(.secondary).frame(width: 40, height: 40)
                  .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                  Text("Nothing playing").font(.system(size: 14, weight: .medium))
                  Text(spotify.playbackNote ?? tr("Start a song in Spotify.")).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
              }
              .padding(8)
            }
          }
          .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
          if spotify.now != nil || room.currentTrack != nil, let note = spotify.playbackNote {
            Text(note).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 8)
          }
          if let line = spotify.statusText, case .problem = spotify.status {
            Text(line).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.top, 8)
              .fixedSize(horizontal: false, vertical: true)
          }
          if !spotify.web.isConnected || !spotify.web.canControl {
            Button(spotify.web.isConnected ? "Reconnect Spotify" : "Connect Spotify") { spotify.web.connect() }
              .buttonStyle(WebButtonStyle(capsule: true)).padding(.horizontal, 8).padding(.top, 8)
          }
          Text("NEXT UP").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.top, 24).padding(.bottom, 4)
          upNext
          if let message = room.message {
            Text(message).font(.caption).foregroundStyle(.red).padding(8)
          }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
      }
    }
    .background(AppTheme.card)
    .thinScrollbars()
    .onChange(of: spotify.web.isConnected) { _, _ in spotify.refreshAhead() }
  }

  /// A word under the song when it will not simply be sung: why not, or what is happening to it.
  private static func caption(_ stage: SpotifyTakeover.Now.Stage) -> String? {
    switch stage {
    case .missing: tr("No karaoke version")
    case .failed: tr("Couldn't check. Trying again.")
    case .preparing: tr("Preparing the karaoke version")
    case .singing, .matching, .queued: nil
    }
  }

  @ViewBuilder private var upNext: some View {
    if let message = spotify.aheadMessage {
      Text(message).font(.system(size: 12)).foregroundStyle(.red).padding(.horizontal, 8)
    } else if spotify.ahead.isEmpty {
      Text("Nothing queued yet.").font(.system(size: 13)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    } else {
      ForEach(spotify.ahead) { item in
        HStack(spacing: 12) {
          Artwork(url: item.match?.artworkURL ?? item.artwork, size: 40, radius: 8)
          VStack(alignment: .leading, spacing: 3) {
            Text(item.spotify.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
            Text(item.spotify.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            if let caption = Self.caption(item.stage) {
              Text(caption).font(.system(size: 11)).foregroundStyle(item.stage == .failed ? Color.orange : .secondary).lineLimit(1)
            }
          }
          Spacer(minLength: 8)
          switch item.stage {
          case .singing: LucideIcon("check", size: 14).foregroundStyle(.green).help("Ready to sing")
          case .preparing, .matching: ProgressView().controlSize(.small)
          case .queued, .missing, .failed: EmptyView()
          }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
      }
    }
  }
}

/// A song Spotify is on that KKaraoke cannot play yet: it is still shown as now playing, with what is happening to it.
private struct SpotifyNowRow: View {
  var now: SpotifyTakeover.Now

  var body: some View {
    HStack(spacing: 12) {
      Artwork(url: now.match?.artworkURL ?? now.artwork, size: 40, radius: 8)
      VStack(alignment: .leading, spacing: 3) {
        Text(now.spotify.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
        Text(now.spotify.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        HStack(spacing: 6) {
          switch now.stage {
          case .matching: ProgressView().controlSize(.mini); Text("Looking for the karaoke version…")
          case .preparing: ProgressView().controlSize(.mini); Text("Preparing the karaoke version. Playing in Spotify meanwhile.")
          case .missing: Text("No karaoke version found. Playing in Spotify.")
          case .failed: Text("Could not look it up. Playing in Spotify.")
          case .singing, .queued: EmptyView()
          }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(8)
  }
}

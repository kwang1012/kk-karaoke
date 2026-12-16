import AppKit
import SwiftUI

/// A string shown to people that follows the Mac's language: errors, notifications, menu titles.
func tr(_ key: String.LocalizationValue) -> String { String(localized: key) }

/// Shared with the web palette, while following the Mac's light/dark appearance.
enum AppTheme {
  static let accent = adaptive(0xd6246e, 0xec4a85)
  static let background = adaptive(0xf5f4f0, 0x09090c)
  static let card = adaptive(0xffffff, 0x131318)
  static let popover = adaptive(0xffffff, 0x232329)
  /// Spotify's own green: what marks "following Spotify" as on.
  static let spotify = Color(red: 0x1d / 255, green: 0xb9 / 255, blue: 0x54 / 255)

  private static func adaptive(_ light: Int, _ dark: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat((value >> 16) & 255) / 255,
          green: CGFloat((value >> 8) & 255) / 255,
          blue: CGFloat(value & 255) / 255, alpha: 1)
      })
  }
}

struct PageHeading: View {
  var title: LocalizedStringKey
  var subtitle: LocalizedStringKey

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 30, weight: .bold, design: .rounded))
      Text(subtitle).font(.callout).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 20)
  }
}

struct Artwork: View {
  var url: URL?
  var size: CGFloat
  var radius: CGFloat = 6

  var body: some View {
    AsyncImage(url: url) { phase in
      switch phase {
      case .success(let image): image.resizable().scaledToFill()
      default:
        ZStack {
          Color.secondary.opacity(0.15)
          LucideIcon("music.note").foregroundStyle(.secondary)
        }
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: radius))
  }
}

/// The artists of a song, led by a "Video" tag when it is a music video (its lyrics are less reliable than a studio song's).
struct ArtistLine: View {
  var track: Track
  var size: CGFloat = 12

  var body: some View {
    HStack(spacing: 6) {
      if track.kind == "video" {
        Text("Video").font(.system(size: size - 2, weight: .medium)).textCase(.uppercase)
          .padding(.horizontal, 4).padding(.vertical, 1)
          .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.secondary.opacity(0.6)) }
          .fixedSize()
      }
      Text(track.artistText).lineLimit(1)
    }
    .font(.system(size: size)).foregroundStyle(.secondary)
  }
}

struct TrackRow: View {
  @Environment(RoomModel.self) private var room
  @Environment(PlayerModel.self) private var player
  @Environment(AppModel.self) private var app
  @Environment(OfflineLibrary.self) private var offline
  @Environment(ReadyStore.self) private var ready
  var track: Track

  @State private var hovering = false

  var body: some View {
    HStack(spacing: 12) {
      Button {
        room.addToQueue(track)
      } label: {
        Artwork(url: track.artworkURL, size: 40, radius: 8)
          .overlay {
            if hovering {
              RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.55))
              LucideIcon("plus").foregroundStyle(.white)
            }
          }
          .overlay(alignment: .bottomTrailing) {
            if ready.contains(track.id) {
              LucideIcon("check", size: 10).foregroundStyle(.black)
                .frame(width: 16, height: 16).background(Color.green, in: Circle())
                .overlay { Circle().strokeBorder(AppTheme.card, lineWidth: 2) }
                .offset(x: 3, y: 3).help("Processed: vocals are separated, ready to sing")
            }
          }
      }
      .buttonStyle(.plain).stableCursor(.link).help("Add to queue").accessibilityLabel("Add \(track.name) to queue")
      VStack(alignment: .leading, spacing: 3) {
        Text(track.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
          .foregroundStyle(player.track?.id == track.id ? AppTheme.accent : .primary)
        ArtistLine(track: track)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if offline.downloading[track.id] != nil { ProgressView().controlSize(.mini) }
      AppMenu(label: "Song actions") {
        AppMenuItem(title: "Add to Queue", icon: "plus") { room.addToQueue(track) }
        AppMenuItem(title: "Play Next", icon: "skip-forward") { room.playNext(track) }
        AppMenuItem(title: "Play Now", icon: "play") { room.playNow(track) }
        AppMenuDivider()
        if offline.isPinned(track.id) {
          AppMenuItem(title: "Remove Download", icon: "trash-2") { offline.unpin(track) }
        } else {
          AppMenuItem(title: "Download for Offline", icon: "download") {
            offline.pin(track, using: app.client)
          }
        }
      }
    }
    .padding(.horizontal, 8).frame(minHeight: 56)
    .background(
      hovering ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 12)
    )
    .contentShape(Rectangle()).onHover { hovering = $0 }
    .contextMenu { actions }
  }

  @ViewBuilder private var actions: some View {
    Button("Add to Queue") { room.addToQueue(track) }
    Button("Play Next") { room.playNext(track) }
    Button("Play Now") { room.playNow(track) }
    Divider()
    if offline.isPinned(track.id) {
      Button("Remove Download") { offline.unpin(track) }
    } else {
      Button("Download for Offline") { offline.pin(track, using: app.client) }
    }
  }

  static func format(_ seconds: TimeInterval) -> String {
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

struct CollectionCard: View {
  var collection: Collection
  @State private var hovering = false

  var body: some View {
    NavigationLink(value: collection) {
      VStack(alignment: .leading, spacing: 8) {
        Artwork(url: collection.artworkURL, size: 152, radius: 8)
          .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        Text(collection.name).font(.callout.weight(.medium)).lineLimit(1)
        Text(collection.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      .frame(width: 152, alignment: .leading)
      .padding(12)
      .background(hovering ? AppTheme.card : .clear, in: RoundedRectangle(cornerRadius: 16))
    }
    .buttonStyle(.plain).stableCursor(.link)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.15), value: hovering)
  }
}

/// A service's mark: its logo in its colour (KKBOX's is its own full-colour app icon, from its brand page, left as it is).
struct ProviderMark: View {
  var source: String
  var size: CGFloat = 22

  static func color(_ source: String) -> Color {
    switch source {
    case "kkbox": Color(red: 0.25, green: 0.55, blue: 1.0)
    case "spotify": Color(red: 0.12, green: 0.78, blue: 0.38)
    case "apple": Color(red: 1.0, green: 0.30, blue: 0.40)
    default: Color(red: 1.0, green: 0.35, blue: 0.30)
    }
  }

  private var asset: String? {
    switch source {
    case "spotify": "brand-spotify"
    case "apple": "brand-applemusic"
    case "ytmusic": "brand-youtubemusic"
    case "kkbox": "brand-kkbox"
    default: nil
    }
  }

  var body: some View {
    Group {
      if source == "kkbox" {
        Image("brand-kkbox").resizable().interpolation(.high).scaledToFit()
      } else if let asset {
        Image(asset).renderingMode(.template).resizable().scaledToFit().foregroundStyle(Self.color(source))
      } else {
        Text("K").font(.system(size: size * 0.62, weight: .heavy, design: .rounded)).foregroundStyle(.white)
          .frame(width: size, height: size).background(Self.color(source), in: RoundedRectangle(cornerRadius: size * 0.28))
      }
    }
    .frame(width: size, height: size).accessibilityHidden(true)
  }
}

/// A chart from another service, shown like a playlist: a cover made of its first songs, its name in the app's
/// language and where it comes from.
struct ChartCard: View {
  var source: String
  var sourceName: String
  var chart: Collection
  @State private var hovering = false

  var body: some View {
    NavigationLink(value: chart) {
      VStack(alignment: .leading, spacing: 8) {
        ChartMosaic(chart: chart)
          .shadow(color: .black.opacity(hovering ? 0.22 : 0.12), radius: 8, y: 4)
        Text(chart.chartTitle(in: source)).font(.callout.weight(.medium)).lineLimit(2)
        Text("\(sourceName) · \(chart.chartSubtitle(in: source))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(10)
      .background(hovering ? AppTheme.card : .clear, in: RoundedRectangle(cornerRadius: 16))
      .contentShape(RoundedRectangle(cornerRadius: 16))
    }
    .buttonStyle(.plain).stableCursor(.link)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.15), value: hovering)
    .accessibilityLabel("\(sourceName) \(chart.chartTitle(in: source))")
  }
}

/// A chart's cover: four different covers of its first songs, once its songs are known (opening the chart afterwards is cached).
struct ChartMosaic: View {
  @Environment(AppModel.self) private var model
  var chart: Collection
  @State private var covers: [URL] = []

  var body: some View {
    Mosaic(covers: covers)
      .task(id: chart.id) {
        guard covers.isEmpty, let client = model.client, let contents = try? await client.contents(of: chart) else { return }
        var seen = Set<URL>()
        covers = contents.tracks.compactMap(\.artworkURL).filter { seen.insert($0).inserted }
      }
  }
}

extension Collection {
  /// The chart's id says what it is: "chart:kkbox:297", "chart:ytmusic:tw:trending".
  private var chartParts: [String] { id.split(separator: ":").map(String.init) }

  /// What a chart is called, in the app's language.
  func chartTitle(in source: String) -> String {
    let key = chartParts.count > 2 ? chartParts[2] : ""
    switch (source, key) {
    case ("kkbox", "297"): return tr("Mandarin")
    case ("kkbox", "390"): return tr("Western")
    case ("kkbox", "308"): return tr("Japanese")
    case ("kkbox", "314"): return tr("Korean")
    case ("kkbox", "304"): return tr("Taiwanese")
    case (_, "tw"): return tr("Taiwan")
    case (_, "hk"): return tr("Hong Kong")
    case (_, "jp"): return tr("Japan")
    case (_, "kr"): return tr("Korea")
    case (_, "us"): return tr("United States")
    case (_, "global"): return tr("Global")
    default: return name
    }
  }

  /// How a chart is ranked.
  func chartSubtitle(in source: String) -> String {
    switch source {
    case "kkbox": return tr("Daily chart")
    case "spotify": return tr("Daily top 50")
    case "apple": return tr("Top songs")
    default: return chartParts.last == "trending" ? tr("Trending 20") : tr("Top 100")
    }
  }
}

/// Four different covers as one square, or the first one alone when there are fewer than four.
struct Mosaic: View {
  var covers: [URL]

  var body: some View {
    Color.secondary.opacity(0.15)
      .aspectRatio(1, contentMode: .fit)
      .overlay {
        if covers.count >= 4 {
          GeometryReader { proxy in
            let side = proxy.size.width / 2
            VStack(spacing: 0) {
              ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 0) {
                  ForEach(0..<2, id: \.self) { column in
                    Artwork(url: covers[row * 2 + column], size: side, radius: 0)
                  }
                }
              }
            }
          }
        } else if let first = covers.first {
          GeometryReader { Artwork(url: first, size: $0.size.width, radius: 0) }
        } else {
          LucideIcon("music.note").foregroundStyle(.secondary)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 8))
  }
}

/// What a screen shows while it loads, fails or has nothing.
enum Load<Value> {
  case idle, loading
  case loaded(Value)
  case failed(String)

  /// Shows the spinner unless there is something to show already: a screen opened again keeps its earlier content.
  mutating func startLoading() { if case .loaded = self { return }; self = .loading }
}

struct ErrorState: View {
  var message: String
  var retry: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label("Can't reach the server", lucide: "wifi.slash")
    } description: {
      Text(message)
    } actions: {
      Button("Try Again", action: retry)
    }
  }
}

/// Keeps a song on this Mac for singing offline: a button that shows the download, then that it is kept.
struct PinButton: View {
  @Environment(AppModel.self) private var app
  @Environment(OfflineLibrary.self) private var offline
  var track: Track

  var body: some View {
    Group {
      if let progress = offline.downloading[track.id] {
        if let fraction = progress {
          ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small)
        } else {
          ProgressView().controlSize(.small)
        }
      } else if offline.isPinned(track.id) {
        Button {
          offline.unpin(track)
        } label: {
          LucideIcon("arrow.down.circle.fill").font(.title3).foregroundStyle(.green)
        }
        .buttonStyle(.plain).stableCursor(.link).help("Downloaded for offline. Click to remove.")
        .accessibilityLabel("Remove \(track.name) from downloads")
      } else {
        Button {
          offline.pin(track, using: app.client)
        } label: {
          LucideIcon("arrow.down.circle").font(.title3)
        }
        .buttonStyle(.plain).stableCursor(.link).help(offline.failures[track.id] ?? tr("Download for offline"))
        .foregroundStyle(offline.failures[track.id] == nil ? Color.primary : Color.red)
        .accessibilityLabel("Download \(track.name) for offline")
      }
    }
    .frame(width: 24)
  }
}

/// Spotify's own mark, from the app's brand assets: green when on, plain when off.
struct SpotifyGlyph: View {
  var size: CGFloat = 20
  var filled = true

  var body: some View {
    Image("brand-spotify").renderingMode(.template).resizable().scaledToFit()
      .frame(width: size, height: size)
      .foregroundStyle(filled ? AppTheme.spotify : Color.secondary)
      .accessibilityHidden(true)
  }
}

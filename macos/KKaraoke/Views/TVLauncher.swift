import SwiftUI

/// What the TV shows while no song is playing. It works like a TV's own menu: a phone's TV remote (or this Mac's arrow
/// keys) moves a selection, OK opens or adds, Back goes up and Home starts over. A chart or playlist opened on the phone
/// with "Show on TV" on opens here too. A mouse works as well. Every tile leads somewhere: there is no text on it that
/// only explains what to do.
struct TVLauncher: View {
  @Environment(AppModel.self) private var app
  @Environment(RoomModel.self) private var room
  @Environment(PlayerModel.self) private var player
  var unit: CGFloat

  private enum Place: Hashable {
    case home
    case source(String)
    case collection(Collection)
    case library
    case queue
  }

  /// How many tiles a row has: the arrow keys move by these.
  private static let homeColumns = 3
  private static let chartColumns = 4
  private static let songColumns = 2

  @State private var place = Place.home
  @State private var sources: [ChartSource] = []
  @State private var songs: Load<[Track]> = .idle
  /// Where the selection is on the screen shown.
  @State private var focus = 0
  /// The selection is on the "Up next" bar above the tiles (its Play button).
  @State private var onBar = false
  /// The service whose charts were last opened, so Back from a chart returns to its list.
  @State private var lastSource: String?
  /// A screen the phone showed that this TV was taken out of (Back or Home on the TV), until the phone shows another.
  @State private var dismissed: Collection?

  private var shown: Place {
    if let screen = room.tvScreen, screen != dismissed { return .collection(screen) }
    return place
  }

  var body: some View {
    VStack(alignment: .leading, spacing: unit * 2) {
      if case .home = shown { header }
      if let track = player.track { readyBar(track) }
      switch shown {
      case .home: home
      case .source(let id): sourceScreen(id)
      case .collection(let collection): trackScreen(title: collectionTitle(collection), source: chartSource(of: collection), tracks: songs, canAdd: true)
      case .library: trackScreen(title: tr("Library"), source: nil, tracks: songs, canAdd: true)
      case .queue: trackScreen(title: tr("Queue"), source: nil, tracks: .loaded(queuedNext), canAdd: false)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, unit * 5).padding(.top, shown == .home ? max(unit * 3, 56) : max(unit * 1.6, 40)).padding(.bottom, unit * 2)
    .animation(.easeOut(duration: 0.2), value: shown)
    .onChange(of: shown) { _, now in focus = 0; onBar = false; room.tvAtHome = now == .home }
    .onChange(of: room.tvScreen) { _, _ in dismissed = nil } // the phone showed another screen, or took the TV home
    .onChange(of: room.tvKey) { _, press in if let press { apply(press.key) } }
    .task(id: app.serverText) { sources = (try? await app.client?.charts()) ?? [] }
    .task(id: songsTask) {
      guard let client = app.client else { return }
      switch shown {
      case .collection(let collection):
        songs = .loading
        do { songs = .loaded(try await client.contents(of: collection).tracks) } catch { songs = .failed(error.localizedDescription) }
      case .library:
        songs = .loading
        do { songs = .loaded(try await client.library()) } catch { songs = .failed(error.localizedDescription) }
      default: break
      }
    }
  }

  private var songsTask: String {
    switch shown {
    case .collection(let collection): return collection.id
    case .library: return "library"
    default: return ""
    }
  }

  // MARK: Keys

  private var chartsOfShownSource: [Collection] {
    if case .source(let id) = shown { return sources.first { $0.id == id }?.charts ?? [] }
    return []
  }

  /// The home's tiles in order: each service, then the Library and the Queue.
  private var homeTiles: [Place] { sources.map { .source($0.id) } + [.library, .queue] }

  /// The songs people queued that are still to come (not the ones played, nor the suggestions): what the phone counts too.
  private var queuedNext: [Track] { room.upcoming.filter { !$0.recommended } }

  private var listedTracks: [Track] {
    if case .queue = shown { return queuedNext }
    if case .loaded(let tracks) = songs { return tracks }
    return []
  }

  /// What the selection can be on now, and how many it has per row.
  private var items: (count: Int, columns: Int) {
    switch shown {
    case .home: (homeTiles.count, Self.homeColumns)
    case .source: (chartsOfShownSource.count, Self.chartColumns)
    case .collection, .library, .queue: (listedTracks.count, Self.songColumns)
    }
  }

  private func apply(_ key: RoomModel.TVKeyPress.Key) {
    let (count, columns) = items
    if onBar {
      switch key {
      case .down: if count > 0 { onBar = false }
      case .ok: if songStarted { room.tvBrowsing = false } else { player.toggle() }
      case .back: onBar = false
      case .home: onBar = false; place = .home; dismissed = room.tvScreen
      default: break
      }
      return
    }
    switch key {
    case .left: if focus % columns > 0 { focus -= 1 }
    case .right: if focus % columns < columns - 1, focus + 1 < count { focus += 1 }
    case .up: if focus - columns >= 0 { focus -= columns } else if player.track != nil { onBar = true }
    case .down:
      if focus + columns < count { focus += columns }
      else if count > 0, focus / columns < (count - 1) / columns { focus = count - 1 }
    case .home:
      if case .home = shown, songStarted { room.tvBrowsing = false; return } // already at the top: back to the song
      place = .home
      dismissed = room.tvScreen
    case .back: goBack()
    case .ok: open()
    }
  }

  private func goBack() {
    switch shown {
    case .home: if songStarted { room.tvBrowsing = false } // Back from the menu's top returns to the song
    case .source, .library, .queue: place = .home
    case .collection:
      if room.tvScreen != nil, room.tvScreen != dismissed {
        dismissed = room.tvScreen // opened by the phone: back is home
        place = .home
      } else {
        place = lastSource.map { .source($0) } ?? .home
      }
    }
  }

  private func open() {
    switch shown {
    case .home: if homeTiles.indices.contains(focus) { go(homeTiles[focus]) }
    case .source: if chartsOfShownSource.indices.contains(focus) { place = .collection(chartsOfShownSource[focus]) }
    case .collection, .library:
      if listedTracks.indices.contains(focus) { room.addToQueue(listedTracks[focus]) }
    case .queue: break
    }
  }

  private func go(_ to: Place) {
    if case .source(let id) = to { lastSource = id }
    place = to
  }

  // MARK: Header

  /// The home's header: the brand, big, and the clock. Inside a list it goes away (see `clock`) to leave room for songs.
  private var header: some View {
    HStack(alignment: .center, spacing: unit * 1.2) {
      Image("AppLogo").resizable().scaledToFit().frame(width: unit * 4.2, height: unit * 4.2)
      Text("KKaraoke").font(.system(size: unit * 3.4, weight: .bold))
      Spacer(minLength: 0)
      clock(big: true)
    }
  }

  private func clock(big: Bool) -> some View {
    TimelineView(.everyMinute) { context in
      if big {
        VStack(alignment: .trailing, spacing: 0) {
          Text(context.date, format: .dateTime.hour().minute()).font(.system(size: unit * 2.6, weight: .semibold)).monospacedDigit()
          Text(context.date, format: .dateTime.year().month().day().weekday(.wide)).font(.system(size: unit * 1.2)).opacity(0.6)
        }
      } else {
        Text(context.date, format: .dateTime.hour().minute()).font(.system(size: unit * 1.9, weight: .semibold)).monospacedDigit().opacity(0.8)
      }
    }
  }

  /// The song that is queued and has not started.
  private var songStarted: Bool { room.tvBrowsing && (player.isPlaying || player.currentTime > 0.5) }

  private func readyBar(_ track: Track) -> some View {
    HStack(spacing: unit) {
      Artwork(url: track.artworkURL, size: unit * 4.2, radius: 6)
      VStack(alignment: .leading, spacing: 2) {
        Text(songStarted ? "Now playing" : "Up next").font(.system(size: unit * 1.1)).opacity(0.6)
        Text("\(track.name) · \(track.artistText)").font(.system(size: unit * 1.7, weight: .semibold)).lineLimit(1)
      }
      Spacer(minLength: 0)
      Button { if songStarted { room.tvBrowsing = false } else { player.toggle() } } label: {
        if songStarted { Label("Lyrics", lucide: "mic") } else { Label("Play", lucide: "play") }
      }
        .buttonStyle(WebButtonStyle(background: .white.opacity(onBar ? 0.45 : 0.2)))
    }
    .padding(unit).background(.white.opacity(onBar ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: unit * 1.2))
    .overlay { RoundedRectangle(cornerRadius: unit * 1.2).strokeBorder(.white.opacity(onBar ? 0.85 : 0), lineWidth: 3) }
  }

  // MARK: Home

  private var home: some View {
    let tiles = homeTiles
    return HStack(alignment: .top, spacing: unit * 1.6) {
      VStack(spacing: unit * 1.6) {
        ForEach(0..<((tiles.count + Self.homeColumns - 1) / Self.homeColumns), id: \.self) { row in
          HStack(spacing: unit * 1.6) {
            ForEach(0..<Self.homeColumns, id: \.self) { column in
              let index = row * Self.homeColumns + column
              if tiles.indices.contains(index) { homeTile(tiles[index], index: index) } else { Color.clear.frame(maxWidth: .infinity) }
            }
          }
          .frame(maxHeight: .infinity)
        }
        if tiles.isEmpty { ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: unit * 13) }
      }
      .frame(maxHeight: .infinity)
      joinTile
    }
    .frame(maxHeight: .infinity)
  }

  @ViewBuilder private func homeTile(_ tile: Place, index: Int) -> some View {
    switch tile {
    case .source(let id):
      let name = sources.first { $0.id == id }?.name ?? ""
      TVTile(unit: unit, focused: focus == index && !onBar, action: { focus = index; go(tile) }) {
        ProviderMark(source: id, size: unit * 5.5)
        Text(name).font(.system(size: unit * 1.9, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
        Text("Charts").font(.system(size: unit * 1.25)).opacity(0.65)
      }
    case .library:
      TVTile(unit: unit, focused: focus == index && !onBar, action: { focus = index; go(tile) }) {
        LucideIcon("library-big", size: unit * 4.5)
        Text("Library").font(.system(size: unit * 1.9, weight: .bold))
        Text("Ready to sing").font(.system(size: unit * 1.25)).opacity(0.65)
      }
    default:
      TVTile(unit: unit, focused: focus == index && !onBar, action: { focus = index; go(tile) }) {
        LucideIcon("list-music", size: unit * 4.5)
        Text("Queue").font(.system(size: unit * 1.9, weight: .bold))
        Text("\(queuedNext.count)").font(.system(size: unit * 1.25)).opacity(0.65)
      }
    }
  }

  private var joinTile: some View {
    VStack(spacing: unit * 1.1) {
      if let code = room.code, let url = room.joinURL {
        StyledQRCode(text: url.absoluteString, size: unit * 11)
        Text(code).font(.system(size: unit * 3, weight: .bold, design: .monospaced)).tracking(unit * 0.3)
      } else {
        ProgressView().tint(.white)
      }
    }
    .padding(unit * 1.6)
    .frame(width: unit * 21).frame(maxHeight: .infinity)
    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: unit * 1.6))
  }

  // MARK: A service's charts

  private func sourceScreen(_ id: String) -> some View {
    let source = sources.first { $0.id == id }
    return VStack(alignment: .leading, spacing: unit * 1.6) {
      HStack(spacing: unit) {
        TVBackButton(unit: unit) { goBack() }
        TVRoundButton(icon: "house", label: "Home", unit: unit) { apply(.home) }
        ProviderMark(source: id, size: unit * 3)
        Text(source?.name ?? "").font(.system(size: unit * 2.6, weight: .bold))
        Spacer(minLength: 0)
        clock(big: false)
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: unit * 1.6), count: Self.chartColumns), alignment: .leading, spacing: unit * 1.6) {
            ForEach(Array((source?.charts ?? []).enumerated()), id: \.element.id) { index, chart in
              TVChartTile(source: id, sourceName: source?.name ?? "", chart: chart, unit: unit, focused: focus == index && !onBar) {
                focus = index
                place = .collection(chart)
              }
              .id(index)
            }
          }
        }
        .onChange(of: focus) { _, index in withAnimation { proxy.scrollTo(index, anchor: .center) } }
      }
    }
  }

  // MARK: Songs

  private func chartSource(of collection: Collection) -> String? {
    let parts = collection.id.split(separator: ":").map(String.init)
    return parts.count > 2 && parts[0] == "chart" ? parts[1] : nil
  }

  private func collectionTitle(_ collection: Collection) -> String {
    chartSource(of: collection).map { collection.chartTitle(in: $0) } ?? collection.name
  }

  /// A list of songs, big enough to read from the sofa. The selected one is added with OK; one already in the queue says so.
  private func trackScreen(title: String, source: String?, tracks: Load<[Track]>, canAdd: Bool) -> some View {
    VStack(alignment: .leading, spacing: unit * 1.4) {
      HStack(spacing: unit) {
        TVBackButton(unit: unit) { goBack() }
        TVRoundButton(icon: "house", label: "Home", unit: unit) { apply(.home) }
        if let source { ProviderMark(source: source, size: unit * 3) }
        Text(title).font(.system(size: unit * 2.6, weight: .bold)).lineLimit(1)
        if case .collection(let collection) = shown, let source {
          Text(collection.chartSubtitle(in: source)).font(.system(size: unit * 1.4)).opacity(0.6)
        }
        Spacer(minLength: 0)
        clock(big: false)
      }
      switch tracks {
      case .idle, .loading: ProgressView().tint(.white).controlSize(.large).frame(maxWidth: .infinity).padding(unit * 6)
      case .failed(let message): Text(message).font(.system(size: unit * 1.6)).opacity(0.7)
      case .loaded(let list):
        ScrollViewReader { proxy in
          ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: unit * 2), GridItem(.flexible())], spacing: unit * 0.8) {
              ForEach(Array(list.enumerated()), id: \.offset) { index, track in
                songRow(index + 1, track, focused: focus == index && !onBar, canAdd: canAdd).id(index)
                  .onTapGesture { focus = index; if canAdd { room.addToQueue(track) } }
              }
            }
          }
          .onChange(of: focus) { _, index in withAnimation { proxy.scrollTo(index, anchor: .center) } }
        }
      }
    }
  }

  private func songRow(_ rank: Int, _ track: Track, focused: Bool, canAdd: Bool) -> some View {
    let queued = canAdd && room.queue.contains { $0.id == track.id }
    return HStack(spacing: unit * 1.1) {
      Text("\(rank)").font(.system(size: unit * 1.6, weight: .bold)).monospacedDigit().opacity(0.5).frame(width: unit * 3, alignment: .trailing)
      Artwork(url: track.artworkURL, size: unit * 4.6, radius: 6)
      VStack(alignment: .leading, spacing: 2) {
        Text(track.name).font(.system(size: unit * 1.7, weight: .semibold)).lineLimit(1)
        Text(track.artistText).font(.system(size: unit * 1.25)).opacity(0.65).lineLimit(1)
      }
      Spacer(minLength: 0)
      if queued { LucideIcon("check", size: unit * 2).foregroundStyle(AppTheme.accent) }
      else if focused && canAdd { LucideIcon("plus", size: unit * 2).opacity(0.8) }
    }
    .padding(unit * 0.6)
    .background(.white.opacity(focused ? 0.2 : queued ? 0.1 : 0), in: RoundedRectangle(cornerRadius: unit))
    .overlay { RoundedRectangle(cornerRadius: unit).strokeBorder(.white.opacity(focused ? 0.85 : 0), lineWidth: 3) }
  }
}

/// One of the big tiles: a quiet glass card. The selected one (or the one under the pointer) has a white frame, like a
/// TV's focus.
private struct TVTile<Content: View>: View {
  var unit: CGFloat
  var focused: Bool
  var action: () -> Void
  @ViewBuilder var content: Content
  @State private var hovering = false

  private var lit: Bool { focused || hovering }

  var body: some View {
    Button(action: action) {
      VStack(spacing: unit * 0.9) { content }
        .padding(unit)
        .frame(maxWidth: .infinity, minHeight: unit * 11, maxHeight: .infinity)
        .background(.white.opacity(lit ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: unit * 1.6))
        .overlay { RoundedRectangle(cornerRadius: unit * 1.6).strokeBorder(.white.opacity(lit ? 0.85 : 0), lineWidth: 3) }
        .scaleEffect(focused ? 1.03 : 1)
        .contentShape(RoundedRectangle(cornerRadius: unit * 1.6))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.12), value: lit)
  }
}

/// A round button of the TV's menu (Back, Home) that lights up under the pointer and dims while pressed.
private struct TVRoundButton: View {
  var icon: String
  var label: String
  var unit: CGFloat
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      LucideIcon(icon, size: unit * 2.2).frame(width: unit * 4, height: unit * 4).contentShape(Circle())
    }
    .buttonStyle(TVRoundButtonStyle()).accessibilityLabel(label).help(label)
  }
}

private struct TVRoundButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    RoundBody(configuration: configuration)
  }

  private struct RoundBody: View {
    let configuration: Configuration
    @State private var hovered = false
    var body: some View {
      configuration.label
        .background(.white.opacity(configuration.isPressed ? 0.4 : hovered ? 0.28 : 0.14), in: Circle())
        .scaleEffect(configuration.isPressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        .onHover { hovered = $0 }
        .stableCursor(.link)
    }
  }
}

private struct TVBackButton: View {
  var unit: CGFloat
  var action: () -> Void
  var body: some View { TVRoundButton(icon: "chevron-left", label: "Back", unit: unit, action: action) }
}

private struct TVChartTile: View {
  var source: String
  var sourceName: String
  var chart: Collection
  var unit: CGFloat
  var focused: Bool
  var action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: unit * 0.7) {
        ChartMosaic(chart: chart)
          .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(focused || hovering ? 0.9 : 0), lineWidth: 3) }
        Text(chart.chartTitle(in: source)).font(.system(size: unit * 1.6, weight: .semibold)).lineLimit(1)
        Text(chart.chartSubtitle(in: source)).font(.system(size: unit * 1.1)).opacity(0.65).lineLimit(1)
      }
      .scaleEffect(focused ? 1.03 : 1)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }
    .animation(.easeOut(duration: 0.12), value: focused)
    .accessibilityLabel("\(sourceName) \(chart.chartTitle(in: source))")
  }
}

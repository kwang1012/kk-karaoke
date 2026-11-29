import SwiftUI

struct BrowseView: View {
  @Environment(AppModel.self) private var model
  @State private var shelves: Load<[String: [Collection]]> = .idle
  @State private var charts: [ChartSource] = []
  @AppStorage("chartSource") private var chartSource = "kkbox"

  private static let sections: [(keyword: String, title: String)] = [
    ("chinese", tr("Chinese")), ("korean", tr("Korean")), ("english", tr("English")), ("japanese", tr("Japanese")),
  ]

  @State private var language = "all"

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        if !charts.isEmpty {
          VStack(alignment: .leading, spacing: 12) {
            Text("Charts").font(.system(size: 22, weight: .bold))
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                ForEach(charts) { source in chip(source.name, selected: shownChartSource == source.id, mark: source.id) { chartSource = source.id } }
              }
            }
            if let source = charts.first(where: { $0.id == shownChartSource }) {
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                ForEach(source.charts) { ChartCard(source: source.id, chart: $0) }
              }
            }
          }
          .padding(.horizontal, 32)
        }
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            languageChip("All", value: "all")
            ForEach(Self.sections, id: \.keyword) { languageChip($0.title, value: $0.keyword) }
          }
          .padding(.horizontal, 32)
        }

        switch shelves {
        case .idle, .loading:
          ProgressView("Finding your next song…").frame(maxWidth: .infinity).padding(40)
        case .failed(let message): ErrorState(message: message) { Task { await load() } }
        case .loaded(let categories):
          if Self.sections.filter({ language == "all" || language == $0.keyword })
            .allSatisfy({ categories[$0.keyword]?.isEmpty ?? true })
          {
            AppEmptyState(
              "No collections yet", lucide: "square.grid.2x2",
              description: Text("Try another language or search for a song."))
          }
          ForEach(Self.sections, id: \.keyword) { section in
            if language == "all" || language == section.keyword,
              let items = categories[section.keyword], !items.isEmpty
            {
              CollectionShelf(title: tr("\(section.title) KTV favorites"), collections: items)
            }
          }
        }
      }
      .padding(.vertical, 24)
    }
    .navigationTitle("Browse")
    .thinScrollbars()
    .task(id: model.serverText) { await load() }
  }

  private var shownChartSource: String { charts.contains { $0.id == chartSource } ? chartSource : (charts.first?.id ?? "") }

  private func languageChip(_ title: String, value: String) -> some View {
    chip(title, selected: language == value) { language = value }
  }

  private func chip(_ title: String, selected: Bool, mark: String? = nil, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if let mark { ProviderMark(source: mark, size: 16) }
        Text(title).font(.system(size: 13, weight: .medium))
      }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .foregroundStyle(selected ? AppTheme.card : Color.secondary)
        .background(selected ? Color.primary : .clear, in: Capsule())
        .overlay {
          Capsule().strokeBorder(selected ? .clear : Color.primary.opacity(0.12))
        }
    }
    .buttonStyle(.plain).stableCursor(.link).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func load() async {
    guard let client = model.client else {
      shelves = .failed("The server address is not valid.")
      return
    }
    shelves.startLoading()
    async let chartList = try? client.charts()
    do { shelves = .loaded(try await client.topCategories(Self.sections.map(\.keyword))) } catch {
      shelves = .failed(error.localizedDescription)
    }
    charts = await chartList ?? []
  }
}

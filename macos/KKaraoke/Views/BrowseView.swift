import SwiftUI

struct BrowseView: View {
  @Environment(AppModel.self) private var model
  @State private var charts: Load<[ChartSource]> = .idle
  @AppStorage("chartSource") private var chartSource = "kkbox"

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        switch charts {
        case .idle, .loading:
          ProgressView("Finding your next song…").frame(maxWidth: .infinity).padding(40)
        case .failed(let message): ErrorState(message: message) { Task { await load() } }
        case .loaded(let sources):
          Text("Charts").font(.system(size: 22, weight: .bold))
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(sources) { source in
                chip(source.name, selected: shown(in: sources) == source.id, mark: source.id) { chartSource = source.id }
              }
            }
          }
          if let source = sources.first(where: { $0.id == shown(in: sources) }) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8)], spacing: 8) {
              ForEach(source.charts) { ChartCard(source: source.id, sourceName: source.name, chart: $0) }
            }
          }
        }
      }
      .padding(.horizontal, 32).padding(.vertical, 24)
    }
    .navigationTitle("Browse")
    .thinScrollbars()
    .task(id: model.serverText) { await load() }
  }

  private func shown(in sources: [ChartSource]) -> String {
    sources.contains { $0.id == chartSource } ? chartSource : (sources.first?.id ?? "")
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
      charts = .failed("The server address is not valid.")
      return
    }
    charts.startLoading()
    do { charts = .loaded(try await client.charts()) } catch { charts = .failed(error.localizedDescription) }
  }
}

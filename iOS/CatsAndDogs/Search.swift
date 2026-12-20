import SwiftUI

struct SearchView: View {
  var rankingTab = false
  @Environment(\.dynamicTypeSize) private var size
  private var active: Bool {
    rankingTab ? store.tab == .trends && store.trendsPath.isEmpty : store.visibleRoute == .search
  }
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @State private var snapshot: TrendSnapshot?
  @State private var board = TrendBoard.all
  @State private var trendRequest = UUID()
  @State private var trendRefresh = UUID()
  private var current: TrendSnapshot? { authorizedScope == store.trendScope ? snapshot : nil }
  private var trends: [Trend] { current?.entries(for: board) ?? [] }
  private var rankedPosts: [RankedPost] { current?.posts(for: board) ?? [] }
  @State private var authorizedScope: String?
  @State private var trendError = ""
  @State private var query = ""
  @State private var items = [Post]()
  @State private var cursor: String?
  @State private var error = ""
  @State private var loading = false
  @State private var retry = 0
  @State private var pageWidth: CGFloat = 375
  @State private var searching = false
  @State private var submitted = false
  @State private var resultRequest = UUID()
  private var searchPrompt: String {
    let font = UIFont.preferredFont(forTextStyle: .body)
    let available = max(100, pageWidth - 132)
    return topics.placeholder { ($0 as NSString).size(withAttributes: [.font: font]).width <= available }
  }
  private var emptySearch: Bool { SearchTopics.terms(query).isEmpty }
  private var topics: SearchTopics { SearchTopics(current) }
  private var showDropdown: Bool { searching && !submitted && active }
  private var ready: Bool { active && phase == .active && store.remoteContentReady }

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if showDropdown {
          TopicDropdown(topics: topics, query: query, choose: choose)
        }
        if emptySearch {
          if !showDropdown {
            boards
          } else if !trendError.isEmpty {
            failure
          } else if current == nil {
            ProgressView().padding()
          } else if topics.hot.isEmpty {
            Text("暂无热门话题").foregroundStyle(.secondary).padding()
          }
        } else {
          results
        }
      }
      .frame(maxWidth: 700).frame(maxWidth: .infinity)
      .id("\(query)-\(showDropdown)")
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
    .scrollDismissesKeyboard(.interactively)
    .background(Color.paper)
    .navigationTitle(rankingTab ? "热榜" : "搜索帖子")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, isPresented: $searching,
                placement: .navigationBarDrawer(displayMode: .always), prompt: Text(verbatim: searchPrompt))
    .onSubmit(of: .search) {
      if emptySearch, let first = topics.personal.first { choose(first) }
      else { submitted = true }
    }
    .onChange(of: query) { _, _ in submitted = false }
    .onChange(of: searching) { _, _ in submitted = false }
    .onChange(of: store.tab) { _, selected in
      if rankingTab && selected != .trends {
        searching = false
        query = ""
      }
    }
    .task(id: "\(ready)-\(store.trendScope)-\(trendRefresh)") {
      guard ready else { return }
      repeat {
        let interval = await loadTrends()
        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
      } while !Task.isCancelled
    }
    .refreshable {
      if emptySearch { trendRefresh = UUID() }
      else if ready { await load() }
    }
    .task(id: "\(query)-\(store.changeCount)-\(retry)-\(ready)") {
      resultRequest = UUID()
      items = []
      cursor = nil
      error = ""
      loading = !emptySearch
      guard ready, !emptySearch else { return }
      guard query.trimmed.unicodeScalars.count <= 120 else {
        loading = false
        error = "搜索文字不能超过 120 个字符。"
        return
      }
      do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
      await load()
    }
  }

  private func choose(_ item: Trend) {
    guard ready, topics.hot.contains(where: { $0.topic == item.topic }) else { return }
    searching = false
    query = ""
    UISelectionFeedbackGenerator().selectionChanged()
    store.selectTopic(item.topic)
  }

  @ViewBuilder private var results: some View {
    if loading && items.isEmpty {
      ProgressView("搜索中…").padding()
    } else if items.isEmpty && error.isEmpty {
      ContentUnavailableView("没有找到相关帖子", systemImage: "magnifyingglass")
    }
    InlineError(message: error)
    if !error.isEmpty && query.trimmed.unicodeScalars.count <= 120 {
      Button("重试", systemImage: "arrow.clockwise") { retry += 1 }
        .buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
    ForEach(items) { PostCard(post: $0) }
    if cursor != nil {
      Button("更多结果") { Task { await load(more: true) } }
        .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(loading)
    }
  }

  @ViewBuilder private var failure: some View {
    InlineError(message: trendError)
    Button("重新加载", systemImage: "arrow.clockwise") { trendRefresh = UUID() }
      .buttonStyle(.bordered).buttonBorderShape(.capsule)
  }

  @ViewBuilder private var boards: some View {
    Group {
      if size.isAccessibilitySize {
        boardPicker.pickerStyle(.menu)
      } else {
        boardPicker.pickerStyle(.segmented)
      }
    }.padding(.horizontal).padding(.top, 10)
      .accessibilityIdentifier("trend-board")
    HStack(spacing: 6) {
      if let pet = board.pet { PetFace(kind: pet, filled: true, size: 18) }
      Text(board.rawValue + "热榜").font(.headline)
      Spacer()
      if let stamp = current?.updatedAt {
        Text(verbatim: TrendSnapshot.clock(stamp))
          .monospacedDigit()
        Text("更新")
      }
    }.font(.caption).foregroundStyle(Color.mutedInk).padding(.horizontal).padding(.top, 16)
    if !trendError.isEmpty {
      failure
    } else if current == nil {
      ProgressView().padding()
    } else if board.isPostBoard {
      if rankedPosts.isEmpty {
        Text("暂无热门" + board.rawValue).foregroundStyle(.secondary).padding()
      }
      ForEach(Array(rankedPosts.enumerated()), id: \.element.postId) { index, post in
        NavigationLink(value: Destination.post(post.postId, nil)) {
          RankedPostRow(post: post, rank: index + 1, article: board == .longPosts)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(index + 1) 名，" + post.authorName + "，" + post.title)
        .accessibilityValue(post.accessibilityScore)
        .accessibilityIdentifier("trend-post-" + post.postId)
        Hairline()
      }
    } else if trends.isEmpty {
      Text("暂无热门话题").foregroundStyle(.secondary).padding()
    }
    ForEach(
      Array(trends.enumerated()),
      id: \.element.topic
    ) { index, item in
      Button {
        UISelectionFeedbackGenerator().selectionChanged()
        store.selectTopic(item.topic)
      } label: {
        HStack(spacing: 13) {
          Text(String(index + 1)).font(.body.bold()).monospacedDigit().foregroundStyle(
            index < 3 ? (board.pet?.ink ?? Color.coral) : Color.mutedInk
          ).frame(minWidth: 28)
          if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.topic).font(.headline).fixedSize(horizontal: false, vertical: true)
              TrendLikes(catLikes: item.catLikes, dogLikes: item.dogLikes)
              Text("热度 " + item.score.formatted() + " · " + String(item.postCount) + " 条动态")
                .font(.caption).foregroundStyle(Color.mutedInk)
            }.frame(maxWidth: .infinity, alignment: .leading)
          } else {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.topic).font(.headline).fixedSize(horizontal: false, vertical: true)
              TrendLikes(catLikes: item.catLikes, dogLikes: item.dogLikes)
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 2) {
              Text("热度 " + item.score.formatted(.number.precision(.fractionLength(0...1))))
                .font(.caption.weight(.medium))
              Text("\(item.postCount) 条动态").font(.caption2)
            }.foregroundStyle(Color.mutedInk)
          }
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.mutedInk)
        }.padding(.horizontal).padding(.vertical, 14).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("trend-" + item.topic)
      Hairline()
    }
  }

  private var boardPicker: some View {
    Picker("热榜分类", selection: $board) {
      ForEach(TrendBoard.allCases, id: \.self) { option in
        Text(option.rawValue).tag(option)
      }
    }
  }

  private func loadTrends() async -> TimeInterval {
    let generation = store.trendScope
    let request = UUID()
    trendRequest = request
    do {
      let result: TrendSnapshot = try await store.api.call("trends")
      guard !Task.isCancelled, generation == store.trendScope, request == trendRequest else { return 30 }
      store.authorizeCovers(result.longPosts ?? [], scope: generation)
      snapshot = result
      authorizedScope = generation
      trendError = ""
      return result.refreshDelay
    } catch {
      if !Task.isCancelled, generation == store.trendScope, request == trendRequest {
        snapshot = nil
        trendError = userMessage(error)
      }
      return 30
    }
  }
  private func load(more: Bool = false) async {
    let search = query.trimmed
    guard ready, !emptySearch, search.unicodeScalars.count <= 120, !more || (!loading && cursor != nil) else { return }
    let request = UUID()
    let revision = store.changeCount
    let scope = store.trendScope
    resultRequest = request
    func acceptsResult() -> Bool {
      request == resultRequest && ready && revision == store.changeCount
        && scope == store.trendScope && search == query.trimmed && !Task.isCancelled
    }
    let pageCursor = more ? cursor : nil
    var parameters = [URLQueryItem(name: "q", value: search)]
    if let pageCursor { parameters.append(.init(name: "cursor", value: pageCursor)) }
    loading = true
    defer { if request == resultRequest { loading = false } }
    do {
      let page: Page<Post> = try await store.api.call("posts", query: parameters)
      guard acceptsResult() else { return }
      if more {
        guard cursor == pageCursor else { return }
        let ids = Set(items.map(\.id))
        items += page.items.filter { !ids.contains($0.id) }
      } else {
        items = page.items
      }
      error = ""
      cursor = page.nextCursor
    } catch {
      if acceptsResult() {
        self.error = userMessage(error)
        items = []
        cursor = nil
      }
    }
  }
}

enum TrendBoard: String, CaseIterable {
  case all = "综合", cats = "猫系", dogs = "狗系", shortPosts = "短帖", longPosts = "长文"
  var isPostBoard: Bool { self == .shortPosts || self == .longPosts }
  var pet: PetKind? {
    switch self { case .all, .shortPosts, .longPosts: nil; case .cats: .cat; case .dogs: .dog }
  }
}

struct TrendSnapshot: Decodable {
  static func clock(_ stamp: TimeInterval, calendar: Calendar = .autoupdatingCurrent) -> String {
    let parts = calendar.dateComponents([.hour, .minute], from: Date(timeIntervalSince1970: stamp))
    return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
  }

  let items: [Trend]
  let cats, dogs: [Trend]?
  let searchSuggestions: [Trend]?
  let shortPosts, longPosts: [RankedPost]?
  let updatedAt, nextRefreshAt, serverTime: Double?
  // Keep each server ranking intact. Device time can differ from the service clock.
  func entries(for board: TrendBoard) -> [Trend] {
    switch board {
    case .all: items
    case .cats: cats ?? []
    case .dogs: dogs ?? []
    case .shortPosts, .longPosts: []
    }
  }
  func posts(for board: TrendBoard) -> [RankedPost] {
    switch board {
    case .all, .cats, .dogs: []
    case .shortPosts: shortPosts ?? []
    case .longPosts: longPosts ?? []
    }
  }
  var refreshDelay: TimeInterval {
    guard let nextRefreshAt, let serverTime else { return 600 }
    return max(1, min(600, nextRefreshAt - serverTime))
  }
}

struct Trend: Decodable {
  let topic: String
  let postCount: Int
  let score: Double
  let catLikes, dogLikes: Int?
}

private struct TrendLikes: View {
  let catLikes, dogLikes: Int?
  var spacing: CGFloat = 12
  var body: some View {
    if let cats = catLikes, let dogs = dogLikes, cats >= 0, dogs >= 0, cats > 0 || dogs > 0 {
      HStack(spacing: spacing) {
        ForEach(PetKind.allCases, id: \.self) { pet in
          HStack(spacing: 3) {
            PetFace(kind: pet, filled: true, size: 17)
            Text((pet == .cat ? cats : dogs).formatted(.number.notation(.compactName)))
              .font(.caption.weight(.semibold)).foregroundStyle(pet.ink)
              .lineLimit(1).minimumScaleFactor(0.85)
          }
        }
      }.accessibilityElement(children: .ignore)
        .accessibilityLabel("猫猫赞 \(cats)，狗狗赞 \(dogs)")
    }
  }
}

struct RankedPost: Decodable {
  let postId, authorName, title: String
  let coverPath: String?
  let score: Double
  let catLikes, dogLikes: Int?

  var accessibilityScore: String {
    let heat = "热度 " + score.formatted()
    guard let catLikes, let dogLikes else { return heat }
    return heat + "，猫猫赞 \(catLikes)，狗狗赞 \(dogLikes)"
  }
}

private struct RankedPostRow: View {
  let post: RankedPost
  let rank: Int
  let article: Bool
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Text(rank.formatted()).font(.headline.bold()).monospacedDigit()
        .foregroundStyle(rank <= 3 ? Color.coral : Color.mutedInk)
        .frame(minWidth: 28)
      let layout = size >= .xxLarge
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
      layout {
        if article { cover }
        VStack(alignment: .leading, spacing: 5) {
          if article {
            title
            author
          } else {
            author
            title
          }
          let heat = Text("热度 " + post.score.formatted(.number.notation(.compactName)))
            .monospacedDigit().font(.caption).foregroundStyle(Color.mutedInk)
          let likes = TrendLikes(catLikes: post.catLikes, dogLikes: post.dogLikes, spacing: 8)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { heat; likes }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { heat; likes }
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.horizontal).padding(.vertical, 14)
    .multilineTextAlignment(.leading).contentShape(Rectangle())
  }

  private var author: some View {
    Text(verbatim: post.authorName).font(article ? .caption : .subheadline.weight(.semibold))
      .foregroundStyle(article ? Color.mutedInk : Color.accentInk)
      .lineLimit(size.isAccessibilitySize ? nil : 1)
  }

  private var title: some View {
    StickerText(post.title, compact: true)
      .font(article ? .headline : .body).foregroundStyle(Color.ink)
      .lineLimit(size.isAccessibilitySize ? nil : 2)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var cover: some View {
    let width: CGFloat = size >= .xxLarge ? 132 : 104
    return Group {
      if let path = post.coverPath, !path.isEmpty {
        MediaView(path: path, canRetry: false, compact: true, cover: true)
      } else {
        Color.softSurface.aspectRatio(16.0 / 9, contentMode: .fit)
          .overlay { Image(systemName: "doc.richtext").foregroundStyle(Color.mutedInk) }
          .clipShape(RoundedRectangle(cornerRadius: 9))
      }
    }.frame(width: width, height: width * 9 / 16).accessibilityHidden(true)
  }
}

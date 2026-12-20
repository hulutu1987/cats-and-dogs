import AVFoundation
import PhotosUI
import SwiftUI

#if DEBUG && targetEnvironment(simulator)
private struct HomePullTestValue: ViewModifier {
  let count: Int
  @ViewBuilder func body(content: Content) -> some View {
    if ProcessInfo.processInfo.environment["CATS_DOGS_HOME_UPDATES_QA"] == "1" {
      content.accessibilityValue("pull-" + String(count))
    } else { content }
  }
}
#endif

// SwiftUI sometimes ends a quick pull without calling the native refresh action.
// Use the list's release position, never an arbitrary drag on a card. The native
// callback and this delayed check share a single claim for the gesture.
struct HomePullCycle {
  private var generation = 0
  private var tracking = false
  private var handledAt: TimeInterval?

  mutating func begin() {
    generation &+= 1
    tracking = true
    handledAt = nil
  }

  mutating func end(overscroll: CGFloat) -> Int? {
    guard tracking else { return nil }
    tracking = false
    guard overscroll >= 100, handledAt == nil else { return nil }
    return generation
  }

  mutating func claim(released: Int? = nil, now: TimeInterval) -> Bool {
    if let released {
      guard generation == released, !tracking, handledAt == nil else { return false }
    } else if let handledAt, tracking || now - handledAt < 0.6 {
      return false
    }
    handledAt = now
    return true
  }
}

private struct HomeRefresh: ViewModifier {
  @EnvironmentObject private var store: Store
  @State private var cycle = HomePullCycle()
  @State private var delayed: Task<Void, Never>?

  @MainActor private func refresh(_ released: Int? = nil) async {
    guard cycle.claim(released: released, now: ProcessInfo.processInfo.systemUptime) else { return }
    await store.pullHomeFeed()
  }

  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      content
        .onScrollPhaseChange { from, to, context in
          if to == .interacting {
            delayed?.cancel()
            cycle.begin()
          } else if from == .interacting {
            let geometry = context.geometry
            let depth = -geometry.contentOffset.y - geometry.contentInsets.top
            guard let turn = cycle.end(overscroll: depth) else { return }
            delayed = Task { @MainActor in
              do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
              await refresh(turn)
            }
          }
        }
        .refreshable { await refresh() }
        .onDisappear { delayed?.cancel() }
    } else {
      content.refreshable { await store.pullHomeFeed() }
    }
  }
}

struct FeedView: View {
  @EnvironmentObject private var store: Store
  @State private var compose = false
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if let topic = store.topic {
          HStack {
            Label(topic, systemImage: "number").font(.headline).foregroundStyle(Color.accentInk)
            Spacer()
            Button("查看全部", systemImage: "xmark") { store.selectTopic(nil) }
              .buttonStyle(.bordered).buttonBorderShape(.capsule)
              .accessibilityIdentifier("clear-feed-topic")
          }.padding(.horizontal).padding(.vertical, 10)
          Hairline()
        }
        if !store.feedError.isEmpty {
          InlineError(message: store.feedError)
          Button("重新加载", systemImage: "arrow.clockwise") { Task { await store.refresh(force: true) } }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        } else if store.changingTopic {
          ProgressView("正在更新动态…").frame(maxWidth: .infinity).padding()
        } else if store.posts.isEmpty {
          ContentUnavailableView {
            Label(
              store.topic == nil ? "还没有动态" : "这个话题暂无公开动态", systemImage: "photo.on.rectangle.angled")
          }
        }
        ForEach(store.posts) { item in
          PostCard(post: item).id(item.id).measuredForReading(post: item, reader: store.me?.id)
        }
        if store.nextCursor != nil {
          Button("加载更多动态") { Task { await store.loadMore() } }
            .buttonStyle(.bordered).buttonBorderShape(.capsule).frame(maxWidth: .infinity).padding(.vertical, 10)
        }
      }.scrollTargetLayout().padding(.bottom, 72).frame(maxWidth: 700).frame(
        maxWidth: .infinity)
    }.monitorReading(
      active: store.tab == .feed && store.feedPath.isEmpty && !compose && store.recovery.isEmpty
    )
    .scrollPosition(id: $store.anchor).id(store.topic).background(Color.paper)
    .scrollBounceBehavior(.always, axes: .vertical)
    .accessibilityIdentifier("home-feed")
    #if DEBUG && targetEnvironment(simulator)
    .modifier(HomePullTestValue(count: store.completedPulls))
    #endif
    .modifier(HomeRefresh())
    .overlay(alignment: .top) {
      if store.topic == nil, store.remoteContentReady, store.feedError.isEmpty,
         !store.homeUpdates.isEmpty {
        HomeUpdateButton(updates: store.homeUpdates)
          .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.16), value: store.homeUpdates.isEmpty)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      TimelineBrand()
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button("搜索帖子", systemImage: "magnifyingglass") { store.navigate(.search) }
        Button("互动通知", systemImage: "bell") { store.navigate(.notices) }
      }
    }
    .overlay(alignment: .bottomTrailing) {
      FloatingCompose { compose = true }.padding(.trailing, 18).padding(.bottom, 12)
    }
    .sheet(isPresented: $compose) { ComposerView() }
  }
}
struct PostCard: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dynamicTypeSize) private var type
  let post: Post
  @State private var acknowledged: Post?
  @State private var busy = false
  @State private var problem = ""
  private var item: Post { acknowledged ?? post }
  var body: some View {
    VStack(spacing: 0) {
      HStack(alignment: .top, spacing: 10) {
        Button {
          openAuthor()
        } label: {
          Avatar(name: post.authorName, avatar: post.authorAvatar).frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain).accessibilityLabel("查看" + post.authorName + "的主页")
        .accessibilityIdentifier("author-for-post-" + post.id)
        VStack(alignment: .leading, spacing: 6) {
          HStack(alignment: .center, spacing: 5) {
            Button(action: openAuthor) {
              Text(verbatim: post.authorName).font(.headline).foregroundStyle(Color.ink)
                .lineLimit(type.isAccessibilitySize ? 2 : 1).tapTarget()
            }.buttonStyle(.plain)
            Spacer(minLength: 3)
            PostShareButton(post: post)
            menu
          }
          if post.originalId != nil {
            RepostRow(post: post)
          } else {
            LocalizedPostContent(original: post.readingSource(expanded: false)) { display in
              VStack(alignment: .leading, spacing: 8) {
                NavigationLink(value: Destination.post(post.id, nil)) {
                  PostOriginLine(post: post).frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: summary(display)))
                .accessibilityHint("打开帖子详情")
                .accessibilityIdentifier("post-" + post.id)
                PostBodyView.reading(post, display: display, timeline: true)
                OriginLabel(marker: post.aiLabel)
                if post.pendingReview { PendingReviewLabel() }
                if post.visibility == "private" {
                  Label("仅自己可见", systemImage: "lock").font(.caption).foregroundStyle(Color.mutedInk)
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          if type.isAccessibilitySize {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 60), spacing: 6)], alignment: .leading)
            { actions }
          } else {
            HStack(spacing: 0) { actions }
          }
          if !problem.isEmpty { InlineError(message: problem) }
        }
      }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 3)
      Hairline()
    }.buttonStyle(.plain).background(Color.timelineSurface)
    .onChange(of: post.myReaction) { _, _ in acknowledged = nil }
    .onChange(of: store.changeCount) {
      _, _ in acknowledged = nil
    }
  }
  private func summary(_ display: String) -> String {
    [post.deviceModel, post.locationCity, MediaCredit.date(post.createdAt),
     post.pendingReview ? "待审核" : nil, post.visibility == "private" ? "仅自己可见" : nil,
     PetSticker.excerpt(display, limit: 128)]
      .compactMap { $0?.trimmed }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private func openAuthor() { store.navigate(.author(post.authorId, post.id)) }
  private var menu: some View {
    Menu {
      Button("查看帖子", systemImage: "doc.text") { store.navigate(.post(post.id, nil)) }
      if let id = post.originalId { Button("查看原帖", systemImage: "arrow.turn.up.left") { store.navigate(.post(id, nil)) } }
      if post.authorId != store.me?.id {
        Button("举报帖子", systemImage: "flag", role: .destructive) {
          store.timelineReport = ReportTarget(post: post.id, comment: nil)
        }
      }
    } label: {
      Image(systemName: "ellipsis").font(.subheadline.weight(.semibold)).foregroundStyle(
        Color.mutedInk
      )
      .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }.accessibilityLabel("帖子操作")
  }
  @ViewBuilder private var actions: some View {
    Button {
      store.navigate(.discussion(post.id))
    } label: {
      ActionGlyph(symbol: "bubble.left", value: item.commentCount)
    }
    .accessibilityLabel("评论，\(item.commentCount) 条").accessibilityIdentifier("reply-" + post.id)
    Button {
      store.repostPrompt = post
    } label: {
      ActionGlyph(
        symbol: store.sentReposts.contains(post.id) ? "checkmark" : "arrow.2.squarepath",
        selected: store.sentReposts.contains(post.id))
    }
    .disabled(!post.allowsRepost || busy || store.submittingReposts.contains(post.id)).accessibilityLabel(
      store.sentReposts.contains(post.id) ? "再次转发" : "转发"
    ).accessibilityIdentifier("repost-" + post.id)
    ForEach(PetKind.allCases, id: \.self) { pet in
      let selected = item.myReaction == pet.rawValue
      let count = pet == .cat ? item.likes : item.dislikes
      Button {
        Task { await vote(pet.rawValue) }
      } label: {
        SentimentGlyph(kind: pet, selected: selected, count: count)
      }
      .disabled(busy)
      .petAction(pet, selected: selected, count: count, id: post.id)
    }
    if let views = post.viewCount {
      ActionGlyph(symbol: "eye", value: views).accessibilityElement(children: .ignore)
        .accessibilityLabel("近30天浏览 \(views) 次")
    }
  }
  private func vote(_ value: Int) async {
    guard !busy else { return }
    busy = true
    problem = ""
    defer { busy = false }
    do {
      let generation = store.changeCount
      let result: Post = try await store.api.call(
        "posts/" + post.id + "/reaction", "PUT", ["value": item.myReaction == value ? 0 : value])
      UISelectionFeedbackGenerator().selectionChanged()
      // A newer verified snapshot may have arrived ahead of this write receipt.
      guard generation == store.changeCount else {
        if let number = result.reactionRevision, number > (store.revision ?? -1) {
          await store.refresh(force: true)
        }
        return
      }
      acknowledged = result
      store.applyPostUpdate(result)
      store.acceptReaction(base: result.reactionBaseRevision, result: result.reactionRevision)
    } catch { problem = userMessage(error) }
  }

}
struct ActionGlyph: View {
  @Environment(\.interestPalette) private var palette
  let symbol: String
  var value: Int? = nil
  var selected = false
  @Environment(\.isEnabled) private var enabled
  var body: some View {
    HStack(spacing: 4) {
      Image(systemName: symbol).font(.subheadline.weight(selected ? .semibold : .regular))
      if let value {
        Text(value.formatted(.number.notation(.compactName))).font(.caption).monospacedDigit()
      }
    }.foregroundStyle(
      enabled ? (selected ? palette.ink : Color.mutedInk) : Color.mutedInk.opacity(0.55)
    )
    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(
      Rectangle())
  }
}
struct Timestamp: View {
  let value: Double
  var concise = false
  var body: some View {
    let date = Date(timeIntervalSince1970: value)
    Group {
      if concise {
        Text(date, format: .relative(presentation: .numeric))
      } else {
        Text(date, format: .dateTime.month().day().hour().minute())
      }
    }.font(.caption).foregroundStyle(Color.mutedInk).lineLimit(1)
      .accessibilityLabel(date.formatted(date: .abbreviated, time: .shortened))
  }
}
struct MediaView: View {
  @EnvironmentObject private var store: Store
  let path: String
  var canRetry = true
  var compact = false
  var timeline = false
  var cover = false
  @State private var image: UIImage?
  @State private var error = ""
  @State private var retry = 0
  var body: some View {
    let nativeRatio = image.map { $0.size.width / max(1, $0.size.height) } ?? 1.65
    let ratio = cover ? (compact ? 16.0 / 9 : 1.85) : (compact ? 1.12 : (timeline ? min(2.4, max(0.9, nativeRatio)) : nativeRatio))
    Color.softSurface.aspectRatio(ratio, contentMode: .fit)
      .overlay {
        if let image {
          GeometryReader { box in
            Image(uiImage: image).resizable().aspectRatio(
              contentMode: compact || timeline ? .fill : .fit
            )
            .frame(width: box.size.width, height: box.size.height).clipped().accessibilityLabel(
              "帖子配图")
          }
        } else if !error.isEmpty {
          if canRetry {
            Button("重新加载图片") { retry += 1 }
          } else {
            Image(systemName: "photo").foregroundStyle(Color.mutedInk).accessibilityLabel("图片暂不可用")
          }
        } else {
          ProgressView()
        }
      }.frame(maxHeight: compact ? 76 : (timeline ? 440 : 500))
      .clipShape(RoundedRectangle(cornerRadius: compact ? 9 : 13, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: compact ? 9 : 13, style: .continuous).strokeBorder(
          Color.timelineLine, lineWidth: 0.5
        ).allowsHitTesting(false)
      }
      .task(id: "\(path)-\(store.changeCount)-\(retry)-\(store.remoteContentReady)") {
        guard store.remoteContentReady else { return }
        error = ""
        if let existing = store.cachedImage(path) { image = existing; return }
        image = nil
        do {
          let loaded = try await store.image(path)
          try Task.checkCancellation()
          image = loaded
        } catch { if !Task.isCancelled { self.error = userMessage(error) } }
      }
  }
}

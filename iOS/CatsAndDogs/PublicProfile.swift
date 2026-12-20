import SwiftUI

struct PublicProfileView: View {
  let author: String?
  let contextPost: String?
  var sharedToken: String?
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var snapshot: ProfileSnapshot?
  @State private var error = ""
  @State private var busy = false
  @State private var confirmBlock = false
  @State private var report: ReportTarget?
  @State private var editingAvatar: Person?
  @State private var request = UUID()
  @State private var generation = -1
  private var endpoint: String {
    sharedToken.map { "profiles/" + $0 } ?? author.map { "users/" + $0 } ?? "me"
  }
  private var route: Destination {
    if let sharedToken { return .sharedProfile(sharedToken) }
    if let author { return .author(author, contextPost) }
    return .publicSelf
  }
  private var query: [URLQueryItem] { contextPost.map { [.init(name: "postId", value: $0)] } ?? [] }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        if let snapshot, generation == store.changeCount {
          identity(snapshot.profile)
          if let stats = snapshot.profile.publication { publication(stats) }
          if let score = snapshot.profile.score { PublicScoreCard(score: score) }
          HStack {
            Text("公开帖子").font(.title2.bold())
            Spacer()
            if let last = snapshot.profile.publication?.lastPublishedAt {
              Text("最近发布 · " + Date(timeIntervalSince1970: last).formatted(.dateTime.month().day()))
                .font(.caption).foregroundStyle(.secondary).accessibilityLabel("最近一次发布")
                .accessibilityValue(
                  Date(timeIntervalSince1970: last).formatted(date: .numeric, time: .omitted))
            }
          }
          if snapshot.posts.isEmpty {
            ContentUnavailableView("暂无公开帖子", systemImage: "rectangle.stack")
          }
          ForEach(snapshot.posts) { post in
            PublicPostRow(post: post).measuredForReading(post: post, reader: store.me?.id)
          }
          if snapshot.cursor != nil {
            Button(busy ? "正在加载…" : "加载更多公开帖子") { Task { await loadMore() } }
              .disabled(busy).buttonStyle(.bordered).buttonBorderShape(.capsule)
              .frame(maxWidth: .infinity)
          }
        } else if !error.isEmpty {
          ContentUnavailableView {
            Label("公开主页暂不可用", systemImage: "person.crop.circle.badge.questionmark")
          } description: {
            Text(error)
          } actions: {
            Button("重新加载") { Task { await reload() } }
          }
        } else {
          ProgressView("读取公开主页…").frame(maxWidth: .infinity)
        }
        if snapshot != nil { InlineError(message: error) }
      }.padding(16).frame(maxWidth: 660).frame(maxWidth: .infinity)
    }.monitorReading(active: store.visibleRoute == route && !confirmBlock)
      .background(Color.paper)
      .navigationTitle(route == .publicSelf ? "我的公开主页" : "个人主页").navigationBarTitleDisplayMode(
        .inline
      )
      .toolbar {
        if let subject = snapshot?.profile.id, subject != store.me?.id {
          Menu {
            Button("举报个人资料", systemImage: "flag") {
              report = ReportTarget(post: sharedToken == nil ? contextPost : nil, comment: nil, userId: subject, profileToken: sharedToken)
            }
            Button("加入黑名单", systemImage: "hand.raised", role: .destructive) { confirmBlock = true }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.accessibilityLabel("作者操作")
        }
      }
      .task(id: "\(store.changeCount)-\(store.connectionUpdate)") { await reload() }
      .refreshable { await reload() }
      .task {
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(30)) } catch { break }
          if store.visibleRoute == route, UIApplication.shared.applicationState == .active,
            !store.rechecking
          {
            await reload(quiet: true)
          }
        }
      }
      .sheet(item: $editingAvatar) { OwnAvatarSheet(profile: $0) }
      .sheet(item: $report) { ReportView(target: $0) }
      .confirmationDialog("加入黑名单后，双方将互相隐藏并取消关注。", isPresented: $confirmBlock, titleVisibility: .visible) {
        Button("确认加入黑名单", role: .destructive) {
          guard let author = snapshot?.profile.id else { return }
          Task {
            do {
              let _: Empty = try await store.api.call("blocks", "POST", ["userId": author])
              snapshot = nil
              store.home()
              await store.refresh(force: true)
            } catch { self.error = userMessage(error) }
          }
        }
      }
  }

  private func identity(_ person: Person) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        if person.id == store.me?.id {
          Button { editingAvatar = person } label: {
            EditableAvatar(name: person.name, value: person.avatar ?? "", size: 52)
          }.buttonStyle(.plain).accessibilityLabel("更换头像")
            .accessibilityValue(AvatarImages.label(person.avatar ?? ""))
            .accessibilityIdentifier("my-public-avatar")
        } else {
          Avatar(name: person.name, avatar: person.avatar, size: 52)
        }
        Text(verbatim: person.name).font(.title2.bold()).lineLimit(2)
        Spacer(minLength: 0)
        if person.id != store.me?.id, let following = person.isFollowing, let followsMe = person.followsMe {
          FollowControl(user: person.id, following: following, followsMe: followsMe,
                        post: contextPost, token: sharedToken) {
            if contextPost == nil && sharedToken == nil && store.visibleRoute == route { dismiss() }
          }
        }
      }
      if !person.bio.isEmpty { Text(InlineLink.styled(AttributedString(person.bio))).font(.subheadline).foregroundStyle(.secondary).opensInlineLinks() }
      ProfileDetails(city: person.city ?? "", website: person.website ?? "")
      if let following = person.followingCount, let followers = person.followerCount {
        HStack(spacing: 22) {
          Text("\(following.formatted()) 关注")
          Text("\(followers.formatted()) 关注者")
        }.font(.subheadline.weight(.medium)).monospacedDigit()
      }
    }.padding(.vertical, 6)
  }

  private func publication(_ value: Publication) -> some View {
    HStack(spacing: 8) {
      statistic("公开发布", value.postCount)
      Rectangle().fill(Color.timelineLine).frame(width: 1, height: 26)
      statistic("原创", value.originalCount)
      Rectangle().fill(Color.timelineLine).frame(width: 1, height: 26)
      statistic("转发", value.repostCount)
    }.padding(.vertical, 12).overlay(alignment: .top) { Hairline() }.overlay(alignment: .bottom) {
      Hairline()
    }
  }
  private func statistic(_ title: String, _ number: Int) -> some View {
    VStack(spacing: 4) {
      Text(number.formatted()).font(.system(.title2, design: .rounded, weight: .bold))
        .foregroundStyle(Color.sea)
      Text(title).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore)
      .accessibilityLabel(title).accessibilityValue(String(number)).accessibilityIdentifier(
        "profile-stat-" + title)
  }

  private func reload(quiet: Bool = false) async {
    if quiet, busy || snapshot == nil { return }
    let nonce = UUID()
    let generation = store.changeCount
    request = nonce
    if !quiet { snapshot = nil }
    error = ""
    busy = false
    do {
      // A concurrent withdrawal between the summary and list reads must never combine two revisions.
      for _ in 0..<3 {
        async let summary: Person = store.api.call(endpoint, query: query)
        async let list: Page<Post> = store.api.call(endpoint + "/posts", query: query)
        let (person, page) = try await (summary, list)
        try Task.checkCancellation()
        guard nonce == request, generation == store.changeCount else { return }
        guard let revision = person.revision, let pageRevision = page.revision,
          person.publication != nil,
          person.score != nil
        else {
          throw Issue(message: "当前服务未提供完整的公开主页，请刷新或检查服务版本。")
        }
        if revision != pageRevision { continue }
        self.generation = generation
        if quiet, let previous = snapshot, previous.revision == revision {
          let updated = Dictionary(uniqueKeysWithValues: page.items.map { ($0.id, $0) })
          let posts = previous.posts.map { updated[$0.id] ?? $0 }
          snapshot = ProfileSnapshot(
            profile: person, posts: posts, cursor: previous.cursor, revision: revision)
        } else {
          snapshot = ProfileSnapshot(
            profile: person, posts: page.items, cursor: page.nextCursor, revision: revision)
        }
        return
      }
      throw Issue(message: "主页刚刚发生变更，请重新加载。")
    } catch {
      if nonce == request && !Task.isCancelled {
        snapshot = nil
        self.error = userMessage(error)
      }
    }
  }
  private func loadMore() async {
    guard !busy, var value = snapshot, let cursor = value.cursor else { return }
    let nonce = request
    busy = true
    defer { if nonce == request { busy = false } }
    do {
      let page: Page<Post> = try await store.api.call(
        endpoint + "/posts", query: query + [.init(name: "cursor", value: cursor)])
      guard nonce == request, generation == store.changeCount else { return }
      guard page.revision == value.revision else {
        await reload()
        return
      }
      let ids = Set(value.posts.map(\.id))
      value.posts.append(contentsOf: page.items.filter { !ids.contains($0.id) })
      value.cursor = page.nextCursor
      snapshot = value
      error = ""
    } catch {
      if nonce == request {
        snapshot = nil
        self.error = userMessage(error)
      }
    }
  }
}

private struct ProfileSnapshot {
  let profile: Person
  var posts: [Post]
  var cursor: String?
  let revision: Int
}
private struct PublicScoreCard: View {
  let score: PublicScore
  @State private var explained = false
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Label("近30天综合分", systemImage: "chart.bar").font(.headline)
        Spacer()
        Button {
          explained.toggle()
        } label: {
          Image(systemName: explained ? "info.circle.fill" : "info.circle").tapTarget()
        }.accessibilityLabel("评分说明").accessibilityValue(explained ? "已展开" : "已折叠")
      }
      HStack(alignment: .lastTextBaseline, spacing: 6) {
        Text(score.display).font(.system(.title, design: .rounded, weight: .bold))
          .accessibilityIdentifier("profile-score")
        if score.value != nil { Text("/ " + String(score.maximum)).font(.headline) }
        Spacer()
        Text("\(score.sampleCount) 条参与记录").font(.caption)
      }
      if explained { Text(score.description).font(.footnote).padding(.top, 4) }
    }.padding(16).foregroundStyle(Color.sea).background(
      Color.mintPaper, in: RoundedRectangle(cornerRadius: 16))

  }
}
private struct PublicPostRow: View {
  let post: Post
  var body: some View {
    if post.originalId != nil {
      RepostRow(post: post).padding(.bottom, 12)
        .overlay(alignment: .bottom) { Hairline() }
        .accessibilityIdentifier("profile-post-" + post.id)
    } else {
      originalRow
    }
  }
  private var originalRow: some View {
    LocalizedPostContent(original: post.readingSource()) { display in
      NavigationLink(value: Destination.post(post.id, nil)) {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 7) {
            Text(post.kind == "long" ? "长文" : "原创")
              .font(.caption.weight(.semibold)).foregroundStyle(Color.fern)
            PostOriginLine(post: post)
            OriginLabel(marker: post.aiLabel)
            if post.displaysArticle {
              PostBodyView.reading(post, display: display)
            } else {
              let fallback = post.displayMedia.first?.kind == "video" ? "视频动态" : "图片动态"
              StickerText(PostTypography.styled(display.isEmpty ? fallback : display, expanded: false), compact: true)
                .lineLimit(3)
            }
            HStack(spacing: 14) {
              Label(String(post.commentCount), systemImage: "text.bubble").accessibilityLabel(
                "\(post.commentCount) 条评论")
              if let views = post.viewCount {
                Label(String(views), systemImage: "eye").accessibilityLabel("近30天浏览 \(views) 次")
              }
            }.font(.caption).foregroundStyle(.secondary)
          }
          if !post.displaysArticle { Spacer() }
          if !post.displaysArticle, let first = post.displayMedia.first, let path = first.thumbnailPath ?? (first.kind == "image" ? first.path : nil) {
            MediaView(path: path, canRetry: false, compact: true).frame(width: 86, height: 76)
              .overlay {
                if first.kind == "video" {
                  Image(systemName: "play.circle.fill").foregroundStyle(.white).shadow(radius: 2)
                }
              }
              .allowsHitTesting(
                false)
          }
          if !post.displaysArticle {
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }
        }.multilineTextAlignment(.leading).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .bottom) { Hairline() }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("profile-post-" + post.id)
    }
  }
}

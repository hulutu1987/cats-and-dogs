import SwiftUI

struct MineView: View {
  @EnvironmentObject private var store: Store
  @State private var items = [Post]()
  @State private var cursor: String?
  @State private var error = ""
  @State private var ready = false
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(items) { PostCard(post: $0) }
        if ready && items.isEmpty && error.isEmpty {
          ContentUnavailableView("还没有发布帖子", systemImage: "square.and.pencil")
        }
        InlineError(message: error)
        if cursor != nil {
          Button("加载更多") { Task { await load(more: true) } }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        if !error.isEmpty {
          Button("重试", systemImage: "arrow.clockwise") { Task { await load() } }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
      }.frame(maxWidth: 700).frame(maxWidth: .infinity)
    }.background(Color.paper).navigationTitle("我的帖子").task(id: store.changeCount) { await load() }
      .refreshable {
        await load()
      }
  }
  private func load(more: Bool = false) async {
    var query: [URLQueryItem] = [.init(name: "mine", value: "1")]
    if more, let cursor { query.append(.init(name: "cursor", value: cursor)) }
    do {
      let page: Page<Post> = try await store.api.call("posts", query: query)
      if more {
        let ids = Set(items.map(\.id))
        items += page.items.filter { !ids.contains($0.id) }
      } else {
        items = page.items
      }
      cursor = page.nextCursor
      ready = true
      error = ""
    } catch {
      if !Task.isCancelled {
        items = []
        cursor = nil
        self.error = userMessage(error)
      }
    }
  }
}
struct NoticeView: View {
  @EnvironmentObject private var push: PushDelegate
  @EnvironmentObject private var store: Store
  @State private var items = [Notice]()
  @State private var cursor: String?
  @State private var error = ""
  @State private var ready = false
  @State private var result = ""
  var body: some View {
    List {
      Section {
        if push.enabled {
          Button {
            Task { await push.disable(store: store) }
          } label: {
            Label("关闭此设备系统通知", systemImage: "bell.slash")
          }
        } else {
          Button {
            Task { await push.enable(store: store) }
          } label: {
            Label("开启系统互动通知", systemImage: "bell.badge")
          }
        }
        if !push.registrationMessage.isEmpty {
          Text(push.registrationMessage).font(.footnote).foregroundStyle(.secondary)
        }
      }
      ForEach(items) { item in
        Button {
          Task {
            do {
              let _: Empty = try await store.api.call(
                "notifications/" + item.id + "/read", "POST", [:])
              if item.kind == "report" {
                result = item.message ?? "举报处理状态已更新。"
              } else if let postID = item.postId {
                store.navigate(.post(postID, item.commentId))
              } else {
                result = "相关内容暂不可用。"
              }
            } catch { self.error = userMessage(error) }
          }
        } label: {
          HStack {
            ZStack(alignment: .bottomTrailing) {
              Avatar(name: item.kind == "report" ? "审" : item.actorName,
                     avatar: item.kind == "report" ? nil : item.actorAvatar, size: 41)
              if item.kind == "like" || item.kind == "dislike" {
                PetFace(kind: item.kind == "like" ? .cat : .dog, filled: true, size: 20)
                  .padding(2).background(Color.timelineSurface, in: Circle()).offset(x: 5, y: 4)
              } else {
                Image(systemName: symbol(for: item.kind)).font(.system(size: 8, weight: .bold))
                  .foregroundStyle(Color.onAccent).frame(width: 17, height: 17)
                  .background(Color.accentInk, in: Circle())
                  .overlay { Circle().strokeBorder(Color.timelineSurface, lineWidth: 1.5) }
              }
            }.padding(.trailing, 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
              Text((item.kind == "report" ? "" : item.actorName + " ") + item.title).fontWeight(
                item.read ? .regular : .semibold)
              Timestamp(value: item.createdAt)
            }
            Spacer()
            if !item.read {
              Circle().fill(Color.fern).frame(width: 8, height: 8).accessibilityLabel("未读")
            }
          }.padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).contentShape(
            Rectangle())
        }.buttonStyle(.plain).listRowBackground(Color.timelineSurface)
      }
      if items.isEmpty && ready && error.isEmpty {
        ContentUnavailableView("暂无互动通知", systemImage: "bell")
      }
      if !error.isEmpty {
        InlineError(message: error)
        Button("重试") { Task { await load() } }
      }
      if cursor != nil { Button("加载更多通知") { Task { await load(more: true) } } }
    }.listStyle(.plain).scrollContentBackground(.hidden).background(Color.timelineSurface)
      .navigationTitle("互动通知").task(id: store.changeCount) { await load() }.refreshable {
        await load()
      }
      .alert(
        "互动通知", isPresented: Binding(get: { !result.isEmpty }, set: { if !$0 { result = "" } })
      ) {
        Button("知道了") {}
      } message: {
        Text(result)
      }
  }
  private func symbol(for kind: String) -> String {
    switch kind {
    case "report": "flag.fill"
    case "repost": "arrow.2.squarepath"
    case "reply": "arrowshape.turn.up.left.fill"
    default: "bubble.left.fill"
    }
  }
  private func load(more: Bool = false) async {
    do {
      let query: [URLQueryItem] = more ? [.init(name: "cursor", value: cursor)] : []
      let page: Page<Notice> = try await store.api.call("notifications", query: query)
      if more {
        let ids = Set(items.map(\.id))
        items += page.items.filter { !ids.contains($0.id) }
      } else {
        items = page.items
      }
      cursor = page.nextCursor
      ready = true
      error = ""
    } catch {
      if !Task.isCancelled {
        items = []
        cursor = nil
        self.error = userMessage(error)
      }
    }
  }
}
struct BlocksView: View {
  @EnvironmentObject private var store: Store
  @State private var items = [Blocked]()
  @State private var error = ""
  @State private var ready = false
  @State private var query = ""
  @State private var selection: Blocked?
  @State private var removing: String?
  @State private var request = UUID()
  private var matches: [Blocked] {
    let keyword = query.trimmed
    if keyword.isEmpty { return items }
    return items.filter { $0.name.localizedStandardContains(keyword) || $0.id.localizedStandardContains(keyword) }
  }
  var body: some View {
    List {
      if !ready && error.isEmpty { ProgressView().frame(maxWidth: .infinity) }
      else if ready && items.isEmpty {
        ContentUnavailableView("黑名单为空", systemImage: "hand.raised",
          description: Text("可在对方的主页菜单中将其加入黑名单。"))
      } else if ready && matches.isEmpty { ContentUnavailableView.search(text: query.trimmed) }
      else if !items.isEmpty {
        Section {
          ForEach(matches) { person in
            HStack(spacing: 12) {
              Avatar(name: person.name, avatar: person.avatar, size: 42)
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: person.name).font(.headline)
                Text(verbatim: "ID " + person.id).font(.caption).lineLimit(1).truncationMode(.middle)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if removing == person.id { ProgressView() }
              else {
                Button("移出") { selection = person }
                  .buttonStyle(.bordered).buttonBorderShape(.capsule)
                  .accessibilityLabel("将" + person.name + "移出黑名单")
                  .accessibilityIdentifier("unblock-" + person.id)
                  .disabled(removing != nil)
              }
            }.padding(.vertical, 3)
          }
        } header: { Text("已屏蔽 \(items.count) 人") }
      }
      if !error.isEmpty { InlineError(message: error); Button("重试") { Task { await load() } } }
    }
    .navigationTitle("黑名单管理")
    .searchable(text: $query, prompt: "搜索昵称或 ID")
    .task(id: store.changeCount) { await load() }
    .refreshable { await load() }
    .confirmationDialog("移出黑名单？", isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
                        titleVisibility: .visible, presenting: selection) { person in
      Button("确认移出") { Task { await remove(person) } }
      Button("取消", role: .cancel) {}
    } message: { person in
      Text("移出后，你和“\(person.name)”可以再次查看彼此的公开内容，原关注关系不会自动恢复。")
    }
  }
  private func remove(_ person: Blocked) async {
    guard removing == nil, let session = store.api.token else { return }
    removing = person.id
    request = UUID()
    defer { removing = nil }
    do {
      let _: Empty = try await store.api.call("blocks/" + person.id, "DELETE")
      guard store.api.token == session else { return }
      items.removeAll { $0.id == person.id }
      error = ""
      await store.refresh(force: true)
      try? await store.reloadMe()
    } catch { self.error = userMessage(error) }
  }
  private func load() async {
    guard removing == nil else { return }
    let ticket = UUID()
    request = ticket
    error = ""
    do {
      let list: Entries<Blocked> = try await store.api.call("blocks")
      guard ticket == request, !Task.isCancelled else { return }
      items = list.items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      ready = true
    } catch { if ticket == request && !Task.isCancelled { self.error = userMessage(error) } }
  }
}

struct SupportView: View {
  @EnvironmentObject private var store: Store
  @State private var rights = ""
  @State private var bodyText = ""
  @State private var error = ""
  @State private var busy = false
  @State private var items = [Ticket]()
  var body: some View {
    Form {
      Section("历史权益查询") { if rights.isEmpty { Text("正在查询…") } else { Text(rights) } }
      Section("联系平台客服") {
        TextField("说明需要协助的问题，请勿填写密码或恢复码。", text: $bodyText, axis: .vertical).lineLimit(3...8)
        ActionButton(title: "发送工单", busy: busy, disabled: bodyText.trimmed.isEmpty) {
          Task {
            busy = true
            defer { busy = false }
            do {
              let _: TicketID = try await store.api.call(
                "me/support", "POST", ["text": bodyText.trimmed])
              bodyText = ""
              await load()
            } catch { self.error = userMessage(error) }
          }
        }
      }
      Section("我的工单") {
        if items.isEmpty { Text("暂无工单").foregroundStyle(.secondary) }
        ForEach(items) { ticket in
          VStack(alignment: .leading, spacing: 6) {
            Text(ticket.text)
            Text(ticket.status == "open" ? "等待处理" : "已处理").font(.footnote).foregroundStyle(
              .secondary)
            if let reply = ticket.reply, !reply.isEmpty { Text("客服回复：" + reply) }
            Timestamp(value: ticket.createdAt)
          }
        }
      }
      if !error.isEmpty {
        InlineError(message: error)
        Button("重新加载") { Task { await load() } }
      }
    }.navigationTitle("权益与客服").task { await load() }.refreshable { await load() }
  }
  private func load() async {
    do {
      let info: Message = try await store.api.call("me/rights")
      rights = info.message
      let list: Entries<Ticket> = try await store.api.call("me/support")
      items = list.items
      error = ""
    } catch { self.error = userMessage(error) }
  }
}

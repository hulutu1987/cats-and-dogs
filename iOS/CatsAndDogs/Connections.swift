import SwiftUI

enum ConnectionList: String, Hashable {
  case following, followers
  var title: String { self == .following ? "我的关注" : "关注我的" }
}

struct Connection: Decodable, Identifiable {
  let id, name, bio: String
  var avatar: String?
  let isFollowing, followsMe: Bool
}

struct IndexedConnection: Identifiable {
  let person: Connection
  let latin: String
  let initials: String
  let letter: String
  var id: String { person.id }

  init(_ person: Connection) {
    self.person = person
    let name = person.name.trimmed
    let romanized = Self.fold(name.applyingTransform(.toLatin, reverse: false) ?? name)
    let words = romanized.split { !$0.isLetter && !$0.isNumber }
    latin = words.joined()
    initials = String(words.compactMap(\.first))
    if let first = latin.first, first.isASCII, first.isLetter {
      letter = String(first).uppercased()
    } else { letter = "#" }
  }

  static func fold(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                 locale: Locale(identifier: "en_US_POSIX"))
  }

  static func sort(_ people: [Connection]) -> [Self] {
    people.map(Self.init).sorted { left, right in
      if left.letter != right.letter {
        if left.letter == "#" { return false }
        if right.letter == "#" { return true }
        return left.letter < right.letter
      }
      if left.latin != right.latin { return left.latin < right.latin }
      return left.id.compare(right.id, options: .numeric) == .orderedAscending
    }
  }

  func matches(_ query: String) -> Bool {
    let value = Self.fold(query.trimmed)
    if value.isEmpty { return true }
    let letters = value.filter { $0.isLetter || $0.isNumber }
    return Self.fold(person.name).contains(value) || person.id.contains(value)
      || (!letters.isEmpty && (latin.contains(letters) || initials.contains(letters)))
  }
}

struct FollowResponse: Decodable {
  let followingCount, followerCount: Int
  let isFollowing, followsMe: Bool
  let revision: Int
}

struct FollowControl: View {
  let user: String
  let following: Bool
  let followsMe: Bool
  var post: String? = nil
  var token: String? = nil
  var onRemoved: (() -> Void)? = nil
  @State private var busy = false
  @State private var error = ""
  @EnvironmentObject private var store: Store

  private var label: String {
    if following { return followsMe ? "互相关注" : "已关注" }
    return followsMe ? "回关" : "关注"
  }
  var body: some View {
    Button {
      Task { await update() }
    } label: {
      Text(label).font(.subheadline.weight(.semibold)).fixedSize(horizontal: true, vertical: true)
        .opacity(busy ? 0 : 1).overlay { if busy { ProgressView().controlSize(.small) } }
    }
    .actionCapsule(prominent: !following).disabled(busy)
    .accessibilityHint(following ? "取消关注" : "关注此用户")
    .accessibilityIdentifier("follow-" + user)
    .alert("关注状态未更新", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
      Button("好") { error = "" }
    } message: { Text(error) }
  }

  private func update() async {
    guard !busy, let session = store.api.token else { return }
    busy = true
    defer { busy = false }
    var context = [String: Any]()
    if let token { context["profileToken"] = token }
    else if let post { context["postId"] = post }
    do {
      let result: FollowResponse = try await store.api.call(
        "users/" + user + "/follow", following ? "DELETE" : "PUT", following ? nil : context)
      guard session == store.api.token else { return }
      if !result.isFollowing && !result.followsMe { onRemoved?() }
      await store.refresh(force: true)
      // Refresh the lists and the originating profile even if a feed poll already got this revision.
      guard session == store.api.token else { return }
      store.connectionUpdate = UUID()
      try? await store.reloadMe()
    } catch { self.error = userMessage(error) }
  }
}

struct ConnectionsView: View {
  let mode: ConnectionList
  @EnvironmentObject private var store: Store
  @Environment(\.dynamicTypeSize) private var type
  @State private var entries: [IndexedConnection]?
  @State private var generation = -1
  @State private var query = ""
  @State private var problem = ""
  @State private var request = UUID()

  private var active: Bool { store.visibleRoute == .connections(mode) }
  private var groups: [(letter: String, people: [IndexedConnection])] {
    guard let entries, generation == store.changeCount else { return [] }
    let buckets = Dictionary(grouping: entries.filter { $0.matches(query) }, by: \.letter)
    return (Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ#").map(String.init)).compactMap { letter in
      buckets[letter].map { (letter, $0) }
    }
  }
  var body: some View {
    let visible = groups
    List {
      ForEach(visible, id: \.letter) { group in
        Section(group.letter) {
          ForEach(group.people) { entry in
            let person = entry.person
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
              : AnyLayout(HStackLayout(spacing: 8))
            layout {
              Button {
                store.navigate(.author(person.id, nil))
              } label: {
                HStack(spacing: 12) {
                  Avatar(name: person.name, avatar: person.avatar, size: 44)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: person.name).font(.headline).lineLimit(1)
                    Text(person.bio.isEmpty ? "ID " + person.id : person.bio)
                      .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                  }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("connection-" + person.id)
              FollowControl(user: person.id, following: person.isFollowing, followsMe: person.followsMe)
            }
          }
        }
      }
    }
    .listStyle(.plain)
    .navigationTitle(mode.title).navigationBarTitleDisplayMode(.inline)
    .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "昵称、拼音或 ID")
    .autocorrectionDisabled().textInputAutocapitalization(.never)
    .overlay {
      if !problem.isEmpty {
        VStack {
          InlineError(message: problem)
          Button("重试") { Task { await load() } }
        }.padding()
      } else if entries == nil || generation != store.changeCount {
        ProgressView()
      } else if visible.isEmpty {
        if !query.trimmed.isEmpty { ContentUnavailableView.search(text: query) }
        else {
          ContentUnavailableView(mode == .following ? "还没有关注任何人" : "还没有人关注你",
                                 systemImage: "person.2")
        }
      }
    }
    .task(id: "\(active)-\(store.changeCount)-\(store.connectionUpdate)") {
      if active { await load() }
    }
    .refreshable { await load() }
  }

  private func load() async {
    let ticket = UUID(), version = store.changeCount
    request = ticket
    problem = ""
    do {
      // Server cursors use relation order. Assemble one revision before sorting and searching A–Z.
      for _ in 0..<3 {
        var cursor: String?
        var revision: Int?
        var collected = [Connection]()
        var seen = Set<String>()
        repeat {
          var parameters = [URLQueryItem(name: "limit", value: "100")]
          if let cursor { parameters.append(.init(name: "cursor", value: cursor)) }
          let page: Page<Connection> = try await store.api.call("me/" + mode.rawValue, query: parameters)
          guard !Task.isCancelled, request == ticket, version == store.changeCount else { return }
          guard let current = page.revision, revision == nil || revision == current else { break }
          revision = current
          collected += page.items
          cursor = page.nextCursor
          if let cursor, !seen.insert(cursor).inserted { break }
          if cursor == nil {
            let index = await Task.detached(priority: .userInitiated) { [collected] in
              IndexedConnection.sort(collected)
            }.value
            guard !Task.isCancelled, request == ticket, version == store.changeCount else { return }
            entries = index
            generation = version
            return
          }
        } while cursor != nil
      }
      throw Issue(message: "列表已更新，请重试。")
    } catch {
      if !Task.isCancelled, request == ticket { problem = userMessage(error); entries = nil }
    }
  }
}

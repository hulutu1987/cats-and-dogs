import SwiftUI

struct PublishingQuote: Decodable {
  let limit, remaining: Int
  let resetAt: Double
  let period, kind: String
  let allowed: Bool
  var resetDescription: String {
    Date(timeIntervalSince1970: resetAt).formatted(.dateTime.month().day().hour().minute()) + " 重置"
  }
  var allowance: String {
    (period == "week" ? "本周长文" : "今日短动态") + "剩余 \(remaining)/\(limit)"
  }
  var exhausted: String {
    (period == "week" ? "本周长文已达上限" : "今日短动态已达上限") + "，" + resetDescription + "。"
  }
  static func fetch(_ api: Service, kind: String, post: String? = nil, version: Int? = nil) async throws -> Self {
    var payload: [String: Any] = ["kind": kind]
    if let post { payload["postId"] = post }
    if let version { payload["version"] = version }
    return try await api.call("posts/quote", "POST", payload)
  }
}

private struct EditingSheet: Identifiable { let id: String }

struct EditorWorkspace: View {
  @Environment(\.interestPalette) private var palette
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var library: EditorDraftLibrary
  @Environment(\.dynamicTypeSize) private var textSize
  @State private var section = 0
  @State private var editing: EditingSheet?
  @State private var deleting: EditorDraft?
  @State private var posts: [Post] = []
  @State private var next: String?
  @State private var filter = "全部"
  @State private var busy = false
  @State private var error = ""
  @State private var short: PublishingQuote?
  @State private var long: PublishingQuote?
  @Environment(\.scenePhase) private var phase
  @State private var readID = UUID()
  private let filters = ["全部", "文字", "图片", "视频", "长文", "转发", "仅自己可见", "待审核"]
  private var matching: [Post] {
    posts.filter { p in
      switch filter {
      case "长文": p.kind == "long"
      case "转发": p.originalId != nil
      case "图片": p.displayMedia.contains { $0.kind == "image" }
      case "视频": p.displayMedia.contains { $0.kind == "video" }
      case "文字": p.displayMedia.isEmpty && p.kind != "long" && p.originalId == nil
      case "仅自己可见": p.visibility == "private"
      case "待审核": p.pendingReview
      default: true
      }
    }
  }
  private var drafts: [EditorDraft] { library.documents.filter { $0.changed || $0.submitted }.sorted { $0.updated > $1.updated } }

  var body: some View {
    List {
      Section {
        let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
          newButton("写动态", symbol: "square.and.pencil", kind: "standard")
          newButton("写长文", symbol: "doc.text", kind: "long")
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
      } footer: {
        if let short, let long {
          VStack(alignment: .leading, spacing: 5) {
            allowanceLine(short)
            allowanceLine(long)
            Text("转发计入短动态，剩余次数不结转。").font(.caption)
          }.padding(.top, 5)
        }
      }
      Section {
        EditorSections(selection: $section, draftCount: drafts.count, palette: palette)
          .frame(minHeight: 34)
          .sensoryFeedback(.selection, trigger: section)
        if section == 0 {
          Menu {
            Picker("筛选类型", selection: $filter) { ForEach(filters, id: \.self) { Text($0).tag($0) } }
          } label: { Label(filter == "全部" ? "全部类型" : filter, systemImage: "line.3.horizontal.decrease.circle") }
          ForEach(matching) { p in
            Button {
              editing = EditingSheet(id: library.open(p))
            } label: {
              row(title: p.originalId == nil ? (p.articleTitle ?? p.text) : (p.commentary.flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? p.text),
                  subtitle: [postType(p), p.pendingReview ? "待审核" : (p.visibility == "private" ? "仅自己可见" : "公开")].joined(separator: " · "),
                  post: p)
            }.accessibilityIdentifier("edit-post-" + p.id)
          }
          if busy { ProgressView().frame(maxWidth: .infinity) }
          else if matching.isEmpty && error.isEmpty { Text(posts.isEmpty ? "还没有发布贴文" : "当前列表中没有此类贴文").foregroundStyle(.secondary) }
          if next != nil { Button("加载更多贴文") { Task { await load(more: true) } }.disabled(busy) }
          if !error.isEmpty { InlineError(message: error); Button("重试") { Task { await load() } } }
        } else {
          ForEach(drafts) { d in
            Button { editing = EditingSheet(id: d.id) } label: {
              row(title: d.title, subtitle: d.submitted ? "发布结果待核对" : (d.postID != nil ? "已发布帖子的修改" : (d.kind == "long" ? "长文草稿" : "动态草稿")), draftTime: d.updated)
            }.accessibilityIdentifier("draft-" + d.id)
              .swipeActions {
                if !d.submitted { Button("删除", role: .destructive) { deleting = d } }
              }
          }
          if drafts.isEmpty { Text("还没有草稿").foregroundStyle(.secondary) }
        }
      }
      if !library.saveError.isEmpty { InlineError(message: library.saveError) }
    }
    .navigationTitle("贴文编辑").navigationBarTitleDisplayMode(.inline)
    .task(id: store.tab) { if store.tab == .editor { await load() } }
    .onChange(of: phase) { _, next in
      if next == .active && store.tab == .editor && editing == nil { Task { await load() } }
    }
    .refreshable { await load() }
    .sheet(item: $editing, onDismiss: { Task { await load() } }) { route in ComposerView(draftID: route.id) }
    .alert("删除这份本机草稿？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { d in
      Button("删除", role: .destructive) { library.discard(d.id) }
      Button("取消", role: .cancel) {}
    }
  }
  private func allowanceLine(_ value: PublishingQuote) -> some View {
    let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    return layout {
      Text(value.allowance).font(.footnote.weight(.medium)).monospacedDigit()
        .foregroundStyle(value.allowed ? Color.ink : Color.coral)
      if !textSize.isAccessibilitySize { Spacer() }
      Text(value.resetDescription).font(.caption)
    }.accessibilityElement(children: .combine)
  }
  private func postType(_ p: Post) -> String {
    if p.originalId != nil { return "转发" }; if p.kind == "long" { return "长文" }
    if p.displayMedia.contains(where: { $0.kind == "video" }) { return "视频" }
    return p.displayMedia.isEmpty ? "文字" : "图文"
  }
  private func row(title: String, subtitle: String, post: Post? = nil, draftTime: Date? = nil) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 5) {
        StickerText(title.trimmed.isEmpty ? subtitle : title, compact: true).lineLimit(2).foregroundStyle(Color.ink)
        HStack {
          Text(subtitle)
          if let draftTime { Text(draftTime, format: .dateTime.month().day().hour().minute()) }
        }.font(.caption).foregroundStyle(Color.mutedInk)
        if let post { PostOriginLine(post: post) }
      }; Spacer(minLength: 10); Image(systemName: "pencil").foregroundStyle(palette.ink)
    }.contentShape(Rectangle()).padding(.vertical, 4)
  }
  private func newButton(_ title: String, symbol: String, kind: String) -> some View {
    Button { editing = EditingSheet(id: library.create(kind: kind)) } label: {
      // The icon never contributes to the title's centre line. Keep symmetric
      // reserves and drop only the decoration when the width gets tight.
      ViewThatFits(in: .horizontal) {
        Text(title).fixedSize()
          .padding(.horizontal, 29)
          .overlay(alignment: .leading) {
            Image(systemName: symbol).font(.body.weight(.semibold))
              .frame(width: 22).accessibilityHidden(true).allowsHitTesting(false)
          }
        Text(title).fixedSize(horizontal: false, vertical: true)
      }
      .font(.headline)
      .multilineTextAlignment(.center)
      .foregroundStyle(kind == "standard" ? palette.onFill : palette.ink)
      .frame(maxWidth: .infinity, minHeight: 26, alignment: .center)
      .contentShape(Rectangle())
    }
    .actionCapsule(prominent: kind == "standard")
    .accessibilityLabel(title)
    .accessibilityIdentifier("new-" + kind)
  }
  private func load(more: Bool = false) async {
    guard !more || !busy else { return }
    let ticket = UUID(); readID = ticket; busy = true
    defer { if ticket == readID { busy = false } }
    do {
      var query = [URLQueryItem(name: "mine", value: "1"), URLQueryItem(name: "limit", value: "30")]
      if more, let next { query.append(.init(name: "cursor", value: next)) }
      let page: Page<Post> = try await store.api.call("posts", query: query)
      guard ticket == readID else { return }
      if more {
        let known = Set(posts.map(\.id)); posts += page.items.filter { !known.contains($0.id) }
      } else { posts = page.items }
      next = page.nextCursor; error = ""
      if !more {
        async let daily = PublishingQuote.fetch(store.api, kind: "standard")
        async let weekly = PublishingQuote.fetch(store.api, kind: "long")
        let values = try await (daily, weekly)
        if ticket == readID { short = values.0; long = values.1 }
      }
    } catch {
      if ticket == readID && !Task.isCancelled {
        if !more { short = nil; long = nil }
        self.error = userMessage(error)
      }
    }
  }
}

/// Scope the selected background to this control without changing UIKit's
/// global appearance or the accessibility roles used by Switch Control.
private struct EditorSections: UIViewRepresentable {
  @Binding var selection: Int
  let draftCount: Int
  let palette: InterestPalette

  func makeUIView(context: Context) -> UISegmentedControl {
    let control = UISegmentedControl(items: ["已发布", "草稿"])
    control.setContentHuggingPriority(.defaultLow, for: .horizontal)
    control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
    return control
  }
  func updateUIView(_ control: UISegmentedControl, context: Context) {
    context.coordinator.selection = $selection
    let title = "草稿（\(draftCount)）"
    if control.titleForSegment(at: 1) != title { control.setTitle(title, forSegmentAt: 1) }
    if control.selectedSegmentIndex != selection { control.selectedSegmentIndex = selection }
    control.selectedSegmentTintColor = UIColor(palette.fill)
    control.setTitleTextAttributes([.foregroundColor: UIColor(palette.onFill)], for: .selected)
  }
  func makeCoordinator() -> Coordinator { Coordinator($selection) }
  final class Coordinator: NSObject {
    var selection: Binding<Int>
    init(_ selection: Binding<Int>) { self.selection = selection }
    @objc func changed(_ control: UISegmentedControl) {
      guard control.selectedSegmentIndex >= 0 else { return }
      selection.wrappedValue = control.selectedSegmentIndex
    }
  }
}

struct RepostConfirmation: View {
  let subject: Post
  @State private var verified: Post?
  @State private var verifiedScope: String?
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var quote: PublishingQuote?
  @State private var busy = false
  @State private var message = ""
  @State private var commentary = ""
  @State private var retry: PendingRepost?
  @State private var prohibited = false
  @State private var cityChoice = PostCityChoice()
  @State private var locating = false
  var body: some View {
    NavigationStack {
      List {
        Section {
          if retry == nil && !prohibited && subject.allowsRepost {
            TextField("添加转发附言（可选）", text: $commentary, axis: .vertical)
              .lineLimit(1...5).disabled(busy).accessibilityIdentifier("repost-commentary")
            EditableLinks(text: $commentary).disabled(busy)
            if commentary.unicodeScalars.count > 3000 {
              Text("附言最多 3,000 字").foregroundStyle(Color.coral).font(.footnote)
            }
          } else if let saved = retry?.commentary { StickerText(saved) }
          if store.remoteContentReady, verifiedScope == store.trendScope, let verified {
            RepostCard(post: verified, interactive: false).listRowSeparator(.hidden)
          }
        }
        Section {
          if prohibited || (verified ?? subject).containsGeneratedMedia {
            InlineError(message: "原帖含 AI 生成的图片或视频，无法转发。")
          } else if verifiedScope != store.trendScope || verified?.allowsRepost != true {
            if message.isEmpty { ProgressView() }
          } else if retry != nil {
            Text("上次转发结果待确认。")
            ActionButton(title: "核对上次转发", busy: busy) { Task { await submit() } }
          } else if let quote {
            if quote.allowed {
              PostOriginPicker(choice: $cityChoice, locating: $locating, preferenceKey: store.editor.cityPreferenceKey)
                .disabled(busy)
              Text("转发占用 1 次短动态发布次数。"+quote.allowance+"。").font(.footnote).foregroundStyle(.secondary)
              ActionButton(title: "确认转发", busy: busy) { Task { await submit() } }
                .disabled(locating || commentary.unicodeScalars.count > 3000).accessibilityIdentifier("confirm-repost")
            } else {
              InlineError(message: quote.exhausted)
              Button("刷新发布次数") { Task { await load() } }
            }
          } else if message.isEmpty { ProgressView("读取发布次数…") }
          if !message.isEmpty { InlineError(message: message); Button("重试") { Task { await load() } } }
        }
      }.navigationTitle("转发贴文").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
        .task(id: "\(store.trendScope)-\(store.remoteContentReady)") {
          await load()
        }
    }.presentationDetents([.large])
  }
  private func load() async {
    guard store.remoteContentReady, !prohibited else { return }
    let scope = store.trendScope
    do {
      if verifiedScope != scope || verified == nil {
        let current: Post = try await store.api.call("posts/" + subject.id)
        guard !Task.isCancelled, store.trendScope == scope else { return }
        verified = current
        verifiedScope = scope
      }
      guard verified?.allowsRepost == true else {
        message = "当前帖子不可转发。"
        return
      }
      retry = try store.editor.pendingRepost(subject.id)
      if retry == nil { quote = try await PublishingQuote.fetch(store.api, kind: "standard") }
      message = ""
    }
    catch { if !Task.isCancelled { message = userMessage(error) } }
  }
  private func submit() async {
    guard !busy, store.remoteContentReady, verifiedScope == store.trendScope, verified?.allowsRepost == true, !prohibited else { return }; busy = true; defer { busy = false }
    do { try await store.repost(subject, city: cityChoice.city, commentary: commentary.trimmed); dismiss() }
    catch let issue as ServiceError where issue.isGeneratedMediaRejection {
      prohibited = true
      message = ""
    }
    catch {
      await load()
      message = userMessage(error)
    }
  }
}

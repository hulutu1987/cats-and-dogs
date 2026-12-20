import LinkPresentation
import MessageUI
import SwiftUI
import UIKit

/// Only a flattened, credited preview is handed to other apps, never a media URL or movie.
struct ShareArtwork {
  let post: Post
  let credit: MediaCredit
  let card: UIImage
  let caption: String

  @MainActor init(post: Post, cover: UIImage?) throws {
    guard post.allowsExternalSharing, let credit = MediaCredit(post) else { throw Self.notAvailable }
    let text = Self.summary(post)
    let credited = cover.map { credit.watermarked($0, cropTo: CGSize(width: 1008, height: 567)) }
    let view = ShareArtworkView(post: post, credit: credit, cover: credited,
                                title: text.title, excerpt: text.excerpt)
      .environment(\.colorScheme, .light)
      .environment(\.dynamicTypeSize, .large)
      .environment(\.displayScale, 3)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 3
    renderer.isOpaque = true
    guard let card = renderer.uiImage else { throw Issue(message: "无法生成分享卡片，请重试。") }
    self.post = post
    self.credit = credit
    self.card = card
    caption = Self.activityCaption(title: text.title, author: post.authorName)
  }

  // Keep links readable on the artwork. The only active link passed to another
  // application is the explicitly requested and verified public post URL.
  static func activityCaption(title: String, author: String) -> String {
    func plain(_ value: String) -> String {
      let copy = NSMutableString(string: value)
      for link in InlineLink.find(in: value).reversed() {
        copy.replaceCharacters(in: link.range, with: "[链接]")
      }
      return copy as String
    }
    return "「" + PetSticker.excerpt(plain(title), limit: 68) + "」 · " + plain(author) + " · cats&dogs"
  }

  static var notAvailable: Issue { Issue(message: "这篇帖子暂时无法公开分享。") }

  static func summary(_ post: Post) -> (title: String, excerpt: String) {
    let fallback = post.displayMedia.first?.kind == "video" ? "视频动态" : "图片动态"
    func cleaned(_ text: String?) -> String {
      let value = (text ?? "").replacingOccurrences(of: "**", with: "")
      return value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    let originalTitle = cleaned(post.articleTitle)
    let introduction = cleaned(post.articleLead)
    let prose = cleaned(post.text)
    let quote = cleaned(post.commentary)
    if post.originalId != nil && !quote.isEmpty {
      return (quote, originalTitle.isEmpty ? prose : originalTitle)
    }
    if !originalTitle.isEmpty {
      return (originalTitle, introduction.isEmpty ? prose : introduction)
    }
    if prose.isEmpty { return (fallback, "") }
    let firstLine = post.text.split(whereSeparator: \.isNewline).first.map { cleaned(String($0)) } ?? ""
    if !firstLine.isEmpty, prose.hasPrefix(firstLine), firstLine.count < 48, prose != firstLine {
      return (firstLine, String(prose.dropFirst(firstLine.count)).trimmed)
    }
    return (prose, "")
  }

  func stillMatches(_ next: Post) -> Bool {
    next.allowsExternalSharing && next.id == post.id && post.authorId == next.authorId
      && next.authorName == post.authorName && next.originalId == post.originalId
      && next.version == post.version && MediaCredit(next) == credit
      && next.articleTitle == post.articleTitle && next.articleLead == post.articleLead
      && next.commentary == post.commentary && next.text == post.text
      && next.displayMedia == post.displayMedia
  }
}

private struct ShareArtworkView: View {
  let post: Post
  let credit: MediaCredit
  let cover: UIImage?
  let title, excerpt: String
  private var hasExcerpt: Bool { !excerpt.isEmpty }
  private var isRepost: Bool { post.originalId != nil }

  var body: some View {
    VStack(spacing: 13) {
      HStack(spacing: 10) {
        PetFace(kind: .cat, filled: true, size: 24)
        Text(petWordmark("cats&dogs"))
          .font(.system(size: 25, weight: .heavy, design: .rounded)).tracking(-1)
        PetFace(kind: .dog, filled: true, size: 24)
      }
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          Avatar(name: post.authorName, size: 38)
          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: post.authorName)
              .font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
            Text(verbatim: MediaCredit.date(post.createdAt))
              .font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color.mutedInk)
          }
          Spacer(minLength: 8)
          let kind = isRepost ? "转发" : post.displaysArticle ? "长文" : "动态"
          Text(verbatim: kind).font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 11).padding(.vertical, 6)
            .foregroundStyle(Color.accentInk).background(Color.accentWash, in: Capsule())
        }
        if let cover {
          Image(uiImage: cover).resizable().scaledToFit().frame(width: 336, height: 189)
            .overlay {
              if post.displayMedia.first?.kind == "video" {
                Image(systemName: "play.fill").foregroundStyle(.white)
                  .padding(14).background(.black.opacity(0.6), in: Circle())
              }
            }
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        VStack(alignment: .leading, spacing: 6) {
          StickerText(PetSticker.excerpt(title, limit: 250), compact: true)
            .font(.system(size: hasExcerpt ? 20 : 22, weight: .bold, design: .rounded))
            .lineLimit(hasExcerpt ? 2 : 4).lineSpacing(2).minimumScaleFactor(0.86)
            .layoutPriority(1)
          if hasExcerpt {
            StickerText(PetSticker.excerpt(excerpt, limit: 220), compact: true)
              .font(.system(size: 15)).lineLimit(3).lineSpacing(2).foregroundStyle(Color.mutedInk)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).clipped()
        if isRepost {
          Label("原帖 · " + credit.name, systemImage: "arrow.2.squarepath")
            .font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(Color.mutedInk)
        }
      }
      .padding(16).frame(width: 368)
      .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .shadow(color: Color.accentInk.opacity(0.07), radius: 8, y: 5)
    }
    .padding(.vertical, 18)
    .frame(width: 400, height: cover == nil ? 300 : 1400 / 3)
    .foregroundStyle(Color.ink)
    .background(LinearGradient(colors: [Color.accentWash, Color.white, PetKind.dog.wash],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
  }
}

struct PostShareButton: View {
  let post: Post
  @State private var presented = false
  var body: some View {
    if post.allowsExternalSharing {
      Button { presented = true } label: {
        Image(systemName: "square.and.arrow.up").font(.subheadline.weight(.medium))
          .foregroundStyle(Color.mutedInk).tapTarget()
      }.buttonStyle(.plain).accessibilityLabel("分享帖子")
        .accessibilityIdentifier("share-post-" + post.id)
        .sheet(isPresented: $presented) { PostShareSheet(post: post) }
    }
  }
}

enum PostShareTarget: String {
  case x, weibo, wechat, messages, more, copy, imageOnly

  var needsLink: Bool { self != .imageOnly }

  // Only launch a client directly if the route accepts the post payload.
  func nativeDestination(link: URL, caption: String) -> URL? {
    switch self {
    case .weibo:
      var route = URLComponents()
      route.scheme = "sinaweibo"
      route.host = "share"
      let text = caption.isEmpty ? link.absoluteString : caption + "\n" + link.absoluteString
      let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
      guard let value = text.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
      route.percentEncodedQuery = "content=" + value
      return route.url
    default: return nil
    }
  }

  // One URL field, encoded separately from the text. Web forms decode a literal "+" as a space.
  func composer(link: URL, caption: String) -> URL? {
    let service: String
    let titleKey: String
    switch self {
    case .x:
      service = "https://twitter.com/intent/tweet"
      titleKey = "text"
    case .weibo:
      service = "https://service.weibo.com/share/share.php"
      titleKey = "title"
    default: return nil
    }
    guard var components = URLComponents(string: service) else { return nil }
    components.queryItems = [
      URLQueryItem(name: "url", value: link.absoluteString),
      URLQueryItem(name: titleKey, value: caption)
    ]
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    return components.url
  }
}

struct PostShareShortcuts: View {
  let select: (PostShareTarget) -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6),
                             count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
      shortcut(.x, "X", symbol: nil, color: .black)
      shortcut(.weibo, "微博", symbol: "at", color: Color(red: 0.83, green: 0.18, blue: 0.12))
      shortcut(.wechat, "微信", symbol: "bubble.left.and.bubble.right.fill",
               color: Color(red: 0.02, green: 0.61, blue: 0.32))
      shortcut(.messages, "iMessage", symbol: "message.fill", color: .blue)
    }
  }

  private func shortcut(_ target: PostShareTarget, _ title: String, symbol: String?, color: Color) -> some View {
    Button { select(target) } label: {
      VStack(spacing: 6) {
        Group {
          if let symbol { Image(systemName: symbol) }
          else { Text(verbatim: "X").fontDesign(.rounded) }
        }
        .font(.system(size: 21, weight: .bold))
        .foregroundStyle(.white).frame(width: 46, height: 46)
        .background(color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.2)))
        Text(verbatim: title).font(.caption.weight(.medium)).foregroundStyle(Color.ink)
          .lineLimit(1).minimumScaleFactor(0.7)
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("分享到" + title)
    .accessibilityHint(target == .wechat ? "在系统分享列表中选微信，再选收件人" : "")
    .accessibilityIdentifier("share-" + target.rawValue)
  }
}

private struct PostShareSheet: View {
  let post: Post
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var artwork: ShareArtwork?
  @State private var failure = ""
  @State private var attempt = 0
  @State private var request: PostShareTarget?
  @State private var activity: OutgoingPost?
  @State private var copied = false
  @State private var includeLink = true

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 15) {
          if let artwork {
            Image(uiImage: artwork.card).resizable().scaledToFit().frame(maxHeight: 308)
              .clipShape(RoundedRectangle(cornerRadius: 20))
              .accessibilityLabel(artwork.caption).accessibilityIdentifier("post-share-preview")
            VStack(alignment: .leading, spacing: 6) {
              Toggle("附带公开链接", isOn: $includeLink)
                .font(.subheadline.weight(.medium)).tint(Color.accentInk)
                .accessibilityIdentifier("share-with-link")
                .onChange(of: includeLink) { _, _ in failure = "" }
              if includeLink {
                #if CATS_DOGS_PUBLIC
                Text("获得链接的人无需登录即可查看分享时的内容。编辑后原链接不变。")
                #else
                Text("获得链接的人无需登录即可查看这条公开贴文。")
                #endif
              }
            }.font(.footnote).foregroundStyle(Color.mutedInk)
            if includeLink {
              VStack(spacing: 8) {
                PostShareShortcuts { request = $0 }
                Text("在系统面板选择微信或 WeChat。若未显示，可复制链接后在微信粘贴。")
                  .font(.footnote).foregroundStyle(Color.mutedInk)
                  .multilineTextAlignment(.center)
                  .accessibilityIdentifier("wechat-share-guide")
              }
            }
            Button {
              request = includeLink ? .more : .imageOnly
            } label: {
              Label(includeLink ? "更多分享" : "分享图片", systemImage: "square.and.arrow.up")
                .frame(maxWidth: .infinity)
            }
            .actionCapsule(prominent: true).accessibilityIdentifier("share-card")
            if includeLink {
              Button {
                request = .copy
              } label: {
                Label(copied ? "链接已复制" : "复制链接", systemImage: copied ? "checkmark" : "link")
                  .frame(maxWidth: .infinity)
              }
              .actionCapsule(prominent: false).accessibilityIdentifier("copy-post-link")
            }
            if request != nil { ProgressView(request == .imageOnly ? "正在生成卡片…" : "正在生成链接…") }
          } else if failure.isEmpty { ProgressView("正在生成分享卡片…").padding(.vertical, 84) }
          if !failure.isEmpty {
            InlineError(message: failure)
            Button("重新加载", systemImage: "arrow.clockwise") { attempt += 1 }.tapTarget()
          }
        }.disabled(request != nil).frame(maxWidth: 430).padding(20).frame(maxWidth: .infinity)
      }
      .navigationTitle("分享帖子").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }
    .sheet(item: $activity) { item in
      switch item.content {
      case .messages(let link):
        PostMessageComposer(link: link) { result in
          activity = nil
          if result == .failed { failure = "信息发送失败，请重试或改用其他分享方式。" }
        }
      case .system(let source):
        OutgoingPostView(source: source) { error in
          guard activity?.id == item.id else { return }
          activity = nil
          if error != nil { failure = "未能完成分享，请重试或选择其他方式。" }
        }
      }
    }
    .task(id: attempt) { await prepare() }
    .task(id: request) { if let request, let artwork { await send(artwork, action: request) } }
    .onChange(of: store.suspended) { _, suspended in
      if suspended { artwork = nil; request = nil; dismiss() }
    }
    .onChange(of: store.me?.id) { _, _ in artwork = nil; request = nil; dismiss() }
  }

  private func verified() async throws -> Post {
    guard store.me != nil, store.remoteContentReady, post.allowsExternalSharing else { throw ShareArtwork.notAvailable }
    let current: Post = try await store.api.call("posts/" + post.id)
    try Task.checkCancellation()
    guard store.remoteContentReady, current.id == post.id, current.allowsExternalSharing else {
      throw ShareArtwork.notAvailable
    }
    return current
  }

  private func prepare() async {
    artwork = nil
    failure = ""
    copied = false
    do {
      let current = try await verified()
      var cover: UIImage?
      if let media = current.displayMedia.first {
        cover = try? await PostBodyMedia.remote(media).image(store: store)
      }
      try Task.checkCancellation()
      artwork = try ShareArtwork(post: current, cover: cover)
    } catch { if !Task.isCancelled { failure = userMessage(error) } }
  }

  private func send(_ prepared: ShareArtwork, action: PostShareTarget) async {
    defer { request = nil }
    copied = false
    failure = ""
    do {
      let current = try await verified()
      guard prepared.stillMatches(current) else {
        artwork = nil
        throw Issue(message: "内容已更新，请重新加载后分享。")
      }
      guard action.needsLink else {
        activity = OutgoingPost(content: .system(.image(prepared.card)))
        return
      }
      let url = try await store.publicPostURL(for: current, card: prepared.card)
      try Task.checkCancellation()
      guard store.remoteContentReady else { throw ShareArtwork.notAvailable }
      if let native = action.nativeDestination(link: url, caption: prepared.caption) {
        if await UIApplication.shared.open(native, options: [:]) { return }
        try Task.checkCancellation()
        guard store.remoteContentReady else { return }
      }
      switch action {
      case .copy:
        UIPasteboard.general.string = url.absoluteString
        copied = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        UIAccessibility.post(notification: .announcement, argument: "链接已复制")
      case .messages where MFMessageComposeViewController.canSendText():
        activity = OutgoingPost(content: .messages(url))
      case .wechat:
        // Keep the entire post in one text item so text-only extensions can
        // accept it. The verified web address goes on its own line.
        activity = OutgoingPost(content: .system(.wechat(url, prepared.caption)))
      case .imageOnly:
        return
      case .x, .weibo, .messages, .more:
        if let composer = action.composer(link: url, caption: prepared.caption) {
          if await UIApplication.shared.open(composer, options: [:]) { return }
          try Task.checkCancellation()
          guard store.remoteContentReady else { return }
        }
        if action != .more {
          UIAccessibility.post(notification: .announcement, argument: "无法打开所选应用，请选择其他分享方式。")
        }
        activity = OutgoingPost(content: .system(.link(url, prepared)))
      }
    } catch { if !Task.isCancelled { failure = userMessage(error) } }
  }
}

private struct OutgoingPost: Identifiable {
  enum Content {
    case messages(URL)
    case system(PostShareSource)
  }

  let id = UUID()
  let content: Content
}

/// Some extensions choose a JPEG over a URL when given both. Offer one type per
/// action, and attach the rendered card to the link's preview metadata only.
enum PostShareSource {
  case image(UIImage)
  case link(URL, ShareArtwork)
  case wechat(URL, String)

  @MainActor var items: [Any] {
    switch self {
    case .image(let image): return [image]
    case .link(let url, let artwork): return [OutgoingPostLink(artwork, address: url)]
    case .wechat(let url, let caption):
      return [caption.isEmpty ? url.absoluteString : caption + "\n" + url.absoluteString]
    }
  }

  @MainActor var extraActions: [UIActivity]? {
    guard case .wechat(let url, _) = self else { return nil }
    return [CopyLinkAndOpenWeChat(link: url)]
  }
}

/// This optional action is distinct from WeChat's share extension. It only
/// copies the link after explicit selection and never chooses a recipient.
private final class CopyLinkAndOpenWeChat: UIActivity {
  private let link: URL
  init(link: URL) {
    self.link = link
    super.init()
  }
  override class var activityCategory: UIActivity.Category { .action }
  override var activityType: UIActivity.ActivityType? { UIActivity.ActivityType("catsdogs.copy-link-wechat") }
  override var activityTitle: String? { "复制链接并打开微信" }
  override var activityImage: UIImage? { UIImage(systemName: "doc.on.clipboard") }
  override func canPerform(withActivityItems items: [Any]) -> Bool {
    guard items.count == 1, let text = items.first as? String else { return false }
    return text == link.absoluteString || text.hasSuffix("\n" + link.absoluteString)
  }
  override func perform() {
    guard let target = URL(string: "weixin://") else { activityDidFinish(false); return }
    UIPasteboard.general.setItems([["public.utf8-plain-text": link.absoluteString]],
                                  options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(600)])
    UIApplication.shared.open(target, options: [:]) { [self] opened in
      activityDidFinish(opened)
    }
  }
}

private final class OutgoingPostLink: NSObject, UIActivityItemSource {
  let artwork: ShareArtwork
  let address: URL
  init(_ artwork: ShareArtwork, address: URL) { self.artwork = artwork; self.address = address }
  func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { address }
  func activityViewController(_ controller: UIActivityViewController,
                              itemForActivityType activityType: UIActivity.ActivityType?) -> Any? { address }
  func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
    let metadata = LPLinkMetadata()
    metadata.originalURL = address
    metadata.url = address
    metadata.title = artwork.caption
    metadata.imageProvider = NSItemProvider(object: artwork.card)
    return metadata
  }
}

private struct OutgoingPostView: UIViewControllerRepresentable {
  let source: PostShareSource
  let finish: @MainActor (Error?) -> Void
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: source.items, applicationActivities: source.extraActions)
    controller.completionWithItemsHandler = { _, _, _, error in
      Task { @MainActor in finish(error) }
    }
    return controller
  }
  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct PostMessageComposer: UIViewControllerRepresentable {
  let link: URL
  let finish: (MessageComposeResult) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
  func makeUIViewController(context: Context) -> MFMessageComposeViewController {
    let controller = MFMessageComposeViewController()
    controller.messageComposeDelegate = context.coordinator
    controller.body = link.absoluteString
    return controller
  }
  func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

  final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
    let finish: (MessageComposeResult) -> Void
    init(finish: @escaping (MessageComposeResult) -> Void) { self.finish = finish }
    func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                      didFinishWith result: MessageComposeResult) {
      finish(result)
    }
  }
}

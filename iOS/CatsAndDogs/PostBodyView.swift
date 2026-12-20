import AVKit
import SwiftUI

enum PostBodyMedia: Identifiable {
  case remote(PostAttachment)
  case local(id: String, kind: String, data: Data)

  var id: String {
    switch self {
    case .remote(let item): item.id
    case .local(let id, _, _): id
    }
  }
  var isVideo: Bool {
    switch self {
    case .remote(let item): item.kind == "video"
    case .local(_, let kind, _): kind == "video"
    }
  }
  var remote: Bool {
    if case .remote = self { return true }
    return false
  }
  var loadKey: String {
    if case .remote(let item) = self { return item.thumbnailPath ?? item.path }
    return id
  }
  var aiLabel: String? {
    if case .remote(let item) = self { return item.aiLabel }
    return nil
  }
  var ratio: CGFloat? {
    if case .remote(let item) = self, let w = item.width, let h = item.height, w > 0, h > 0 {
      return CGFloat(w) / CGFloat(h)
    }
    return nil
  }

  @MainActor func image(store: Store, full: Bool = false) async throws -> UIImage? {
    switch self {
    case .remote(let item):
      if full && !isVideo {
        let bytes = try await store.api.bytes(path: item.path)
        return try await Task.detached(priority: .userInitiated) { try decodeImage(bytes, maximum: 4096) }.value
      }
      guard let path = item.thumbnailPath ?? (isVideo ? nil : item.path) else { return nil }
      return try await store.image(path)
    case .local(_, let kind, let bytes):
      if kind != "video" {
        return try await Task.detached(priority: .utility) {
          try decodeImage(bytes, maximum: full ? 4096 : 1000)
        }.value
      }
      return try await Task.detached(priority: .utility) {
        let mov = bytes.count >= 12 && bytes[8..<12] == Data("qt  ".utf8)
        let url = try LocalMedia.temporary(bytes, suffix: mov ? "mov" : "mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1000, height: 1000)
        let thumbnail = try await generator.image(at: .zero)
        return UIImage(cgImage: thumbnail.image)
      }.value
    }
  }
}

/// Links are detected from visible text after formatting. Never interpret HTML or arbitrary Markdown targets.
enum PostTypography {
  static func styled(_ text: String, expanded: Bool) -> AttributedString {
    let excerpt = expanded ? text : PetSticker.excerpt(text, limit: 650)
    var result = AttributedString()
    let body: Font = expanded ? .title3 : .body
    for (index, raw) in excerpt.components(separatedBy: "\n").enumerated() {
      if index > 0 { result += AttributedString("\n") }
      var line = raw[...]
      var font = body
      var quoted = false
      for marker in ["### ", "## ", "# ", "> ", "- ", "* "] where line.hasPrefix(marker) {
        line = line.dropFirst(marker.count)
        switch marker {
        case "### ", "## ", "# ": font = expanded ? .title2.bold() : .headline
        case "> ": quoted = true; result += AttributedString("▏")
        default: result += AttributedString("• ")
        }
        break
      }
      while !line.isEmpty {
        var run = line
        var next = line.endIndex
        var emphasized = false
        if let start = line.range(of: "**"),
           let end = line[start.upperBound...].range(of: "**"), start.upperBound < end.lowerBound {
          if start.lowerBound == line.startIndex {
            run = line[start.upperBound..<end.lowerBound]; emphasized = true; next = end.upperBound
          } else {
            run = line[..<start.lowerBound]; next = start.lowerBound
          }
        }
        var part = AttributedString(String(run))
        part.font = emphasized ? font.bold() : font
        if quoted { part.foregroundColor = Color.mutedInk }
        result += part
        line = line[next...]
      }
    }
    result = InlineLink.styled(result, truncated: !expanded && text.count > excerpt.count)
    if !expanded && text.count > excerpt.count { result += AttributedString("…") }
    return result
  }
}

struct PostBodyView: View {
  var text: String
  let media: [PostBodyMedia]
  let layout, placement, kind: String
  let expanded: Bool
  var articleTitle: String?
  var articleLead: String?
  var mediaParagraphs: [Int]?
  var hasArticleCover: Bool?
  var source: Post?
  var timeline = false
  @Environment(\.dynamicTypeSize) private var type
  @EnvironmentObject private var store: Store
  @State private var opened: PostBodyMedia?
  @State private var playingInline = false

  var body: some View {
    VStack(alignment: .leading, spacing: kind == "long" ? 12 : 8) {
      if kind == "long" {
        article
      } else {
        if placement == "before" { gallery }
        if !text.isEmpty { paragraph(text) }
        if placement != "before" { gallery }
      }
    }.fullScreenCover(item: $opened) { initial in
      if !initial.remote || store.remoteContentReady {
        PostMediaViewer(items: media, initial: initial.id, post: source)
      } else {
        Color.black.ignoresSafeArea()
      }
    }
    .onChange(of: store.suspended) { _, suspended in
      if suspended, media.contains(where: { $0.remote }) { opened = nil; playingInline = false }
    }
    .onChange(of: store.changeCount) { _, _ in opened = nil; playingInline = false }
    .onChange(of: media.map(\.loadKey)) { _, _ in opened = nil; playingInline = false }
  }

  @ViewBuilder private func paragraph(_ value: String) -> some View {
    let styled = PostTypography.styled(value, expanded: expanded)
    let prose = StickerText(styled)
      .foregroundStyle(Color.ink).lineSpacing(expanded ? 5 : 3)
      .lineLimit(expanded || type.isAccessibilitySize ? nil : 7)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    if expanded { prose.textSelection(.enabled) }
    else if styled.runs.contains(where: { $0.link != nil }) { prose }
    else { detailLink { prose } }
  }

  @ViewBuilder private func detailLink<Content: View>(hasLink: Bool = false, @ViewBuilder _ body: () -> Content) -> some View {
    if timeline, !hasLink, let post = source {
      NavigationLink(value: Destination.post(post.id, nil)) { body() }.buttonStyle(.plain)
    } else { body() }
  }

  @ViewBuilder private var article: some View {
    let hasCover = hasArticleCover != false && media.first?.isVideo == false
    if hasCover, let cover = media.first {
      Color.softSurface.aspectRatio(16.0 / 9, contentMode: .fit)
        .overlay {
          if timeline && !expanded { detailLink { labeledTile(cover, single: false) } }
          else { tile(cover, single: false) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
    detailLink(hasLink: !InlineLink.find(in: [articleTitle, articleLead].compactMap { $0 }.joined(separator: "\n")).isEmpty) {
      VStack(alignment: .leading, spacing: 8) {
        if let articleTitle, !articleTitle.trimmed.isEmpty {
          StickerText(InlineLink.styled(AttributedString(articleTitle)), compact: true)
            .font(expanded ? .title.bold() : .title3.bold())
            .foregroundStyle(Color.ink)
            .lineLimit(expanded || type.isAccessibilitySize ? nil : 3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("article-title")
        }
        if let articleLead, !articleLead.trimmed.isEmpty {
          StickerText(InlineLink.styled(AttributedString(articleLead)), compact: true)
            .font(expanded ? .body : .subheadline).foregroundStyle(Color.mutedInk)
            .lineSpacing(3).lineLimit(expanded || type.isAccessibilitySize ? nil : 3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("article-lead")
        }
      }
    }
    if expanded {
      if articleTitle != nil || articleLead != nil { Hairline() }
      let inline = Array(media.dropFirst(hasCover ? 1 : 0))
      let blocks = ArticleBlock.ordered(text: text, mediaCount: inline.count, positions: mediaParagraphs)
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        switch block {
        case .prose(let value): paragraph(value)
        case .attachment(let index):
          tile(inline[index], single: true)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
      }
    } else {
      // Older articles do not have an authored lead.
      if (articleLead ?? "").trimmed.isEmpty && !text.isEmpty { paragraph(text) }
      detailLink {
        Label("阅读全文", systemImage: "text.alignleft")
          .font(.footnote.weight(.semibold)).foregroundStyle(Color.accentInk)
      }
    }
  }

  @ViewBuilder private var gallery: some View {
    if !media.isEmpty {
      if media.count == 1 || layout == "stack" {
        VStack(spacing: 3) { ForEach(media) { item in tile(item, single: true) } }
          .clipShape(RoundedRectangle(cornerRadius: 13))
      } else if layout != "grid" || media.count > 4 {
        PostMediaGrid(items: media, layout: layout, cellSize: 160) { item in
          tile(item, single: false)
        }
      } else {
        Color.clear.aspectRatio(1.55, contentMode: .fit)
          .overlay {
            GeometryReader { box in
              let gap: CGFloat = 3
              let w = max(0, (box.size.width - gap) / 2)
              let h = max(0, (box.size.height - gap) / 2)
              HStack(spacing: gap) {
                if media.count == 2 {
                  tile(media[0], single: false).frame(width: w)
                  tile(media[1], single: false).frame(width: w)
                } else if media.count == 3 {
                  tile(media[0], single: false).frame(width: w)
                  VStack(spacing: gap) {
                    tile(media[1], single: false).frame(height: h)
                    tile(media[2], single: false).frame(height: h)
                  }.frame(width: w)
                } else {
                  VStack(spacing: gap) {
                    tile(media[0], single: false).frame(height: h)
                    tile(media[2], single: false).frame(height: h)
                  }.frame(width: w)
                  VStack(spacing: gap) {
                    tile(media[1], single: false).frame(height: h)
                    tile(media[3], single: false).frame(height: h)
                  }.frame(width: w)
                }
              }
            }
          }.clipShape(RoundedRectangle(cornerRadius: 13))
      }
    }
  }

  @ViewBuilder private func tile(_ item: PostBodyMedia, single: Bool) -> some View {
    if expanded && playingInline && media.count == 1, case .remote(let clip) = item, item.isVideo {
      ClipPlayer(attachment: clip, post: source, requested: $playingInline)
    } else if expanded || timeline {
      Button {
        if expanded, media.count == 1, item.isVideo, case .remote = item { playingInline = true }
        else { opened = item }
      } label: { labeledTile(item, single: single) }
        .buttonStyle(.plain)
        .accessibilityLabel(item.isVideo ? "播放视频" : "查看原图")
        .accessibilityIdentifier(item.isVideo ? "play-video" : "open-photo-" + item.id)
    } else {
      labeledTile(item, single: single)
    }
  }

  private func labeledTile(_ item: PostBodyMedia, single: Bool) -> some View {
    MediaTile(item: item, single: single, inlineArticle: kind == "long" && single).overlay(alignment: .bottomLeading) {
      if media.count > 1, item.aiLabel == "ai_generated" {
        Text("AI 来源声明").font(.caption2.weight(.semibold))
          .foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
          .background(.black.opacity(0.75), in: Capsule()).padding(5)
      }
    }
  }
}

private struct MediaTile: View {
  let item: PostBodyMedia
  let single: Bool
  let inlineArticle: Bool
  @EnvironmentObject private var store: Store
  @State private var image: UIImage?
  @State private var failed = false
  var body: some View {
    let ratio = item.ratio ?? image.map { $0.size.width / max(1, $0.size.height) } ?? (item.isVideo ? 16.0/9 : 4.0/3)
    Group {
      if single { Color.softSurface.aspectRatio(min(2, max(0.75, ratio)), contentMode: .fit) }
      else { Color.softSurface }
    }.overlay {
      GeometryReader { geometry in
        ZStack {
          if let image {
            Image(uiImage: image).resizable().aspectRatio(contentMode: inlineArticle ? .fit : .fill)
              .frame(width: geometry.size.width, height: geometry.size.height).clipped().accessibilityLabel("帖子配图")
          } else if failed || item.isVideo {
            Image(systemName: item.isVideo ? "film" : "photo").foregroundStyle(Color.mutedInk)
          } else {
            ProgressView()
          }
          if item.isVideo {
            Image(systemName: "play.fill").foregroundStyle(.white).padding(11)
              .background(.black.opacity(0.65), in: Circle()).accessibilityHidden(true)
          }
        }.frame(width: geometry.size.width, height: geometry.size.height)
      }
    }.clipped().contentShape(Rectangle())
      .task(id: item.loadKey + "/\(store.changeCount)/\(item.remote && store.remoteContentReady)") {
        guard !item.remote || store.remoteContentReady else { return }
        failed = false
        if item.remote, let cached = store.cachedImage(item.loadKey) { image = cached; return }
        image = nil
        do {
          let loaded = try await item.image(store: store)
          try Task.checkCancellation()
          image = loaded
        } catch { if !Task.isCancelled { failed = true } }
      }
  }
}

private struct PostMediaViewer: View {
  let items: [PostBodyMedia]
  @State private var selected: String
  @Environment(\.dismiss) private var dismiss
  let post: Post?
  init(items: [PostBodyMedia], initial: String, post: Post?) {
    self.post = post
    self.items = items; _selected = State(initialValue: initial)
  }
  var body: some View {
    NavigationStack {
      TabView(selection: $selected) {
        ForEach(items) { item in
          Group {
            if selected != item.id { Color.black }
            else if !item.isVideo { FullPostImage(item: item, post: post) }
            else {
              switch item {
              case .remote(let clip): GalleryMovie(attachment: clip, post: post)
              case .local(_, _, let data): DraftClipPreview(data: data)
              }
            }
          }.tag(item.id)
        }
      }.tabViewStyle(.page(indexDisplayMode: items.count > 1 ? .always : .never))
        .safeAreaInset(edge: .bottom) {
          if let item = items.first(where: { $0.id == selected }), let label = item.aiLabel {
            OriginLabel(marker: label).padding(.bottom, 6)
          }
        }
        .background(Color.black).navigationTitle("\((items.firstIndex { $0.id == selected } ?? 0) + 1) / \(items.count)")
        .navigationBarTitleDisplayMode(.inline).toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
    }.preferredColorScheme(.dark)
  }
}

private struct GalleryMovie: View {
  let attachment: PostAttachment
  let post: Post?
  @State private var play = true
  var body: some View { ClipPlayer(attachment: attachment, post: post, requested: $play) }
}

private struct FullPostImage: View {
  let item: PostBodyMedia
  let post: Post?
  @EnvironmentObject private var store: Store
  @State private var image: UIImage?
  @State private var error = ""
  @State private var attempt = 0
  var body: some View {
    Group {
      if let image {
        if let post, case .remote(let part) = item, MediaCredit(post) != nil {
          DownloadAction(post: post, attachment: part) { show in
            ZoomableImage(image: image, download: show)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("原图")
              .accessibilityHint("双击缩放，长按下载")
              .accessibilityIdentifier("full-photo-" + part.id)
              .accessibilityAction(named: "下载图片") { show() }
          }
        } else {
          ZoomableImage(image: image).accessibilityLabel("原图")
        }
      }
      else if error.isEmpty { ProgressView("读取原图…").tint(.white) }
      else {
        VStack {
          Text(error)
          Button("重试", systemImage: "arrow.clockwise") { attempt += 1 }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
      }
    }.task(id: item.loadKey + "/\(attempt)/\(store.changeCount)") {
      image = nil; error = ""
      do {
        let value = try await item.image(store: store, full: true)
        try Task.checkCancellation()
        image = value
      } catch { if !Task.isCancelled { self.error = userMessage(error) } }
    }
  }
}

private struct ZoomableImage: UIViewRepresentable {
  let image: UIImage
  var download: (() -> Void)?
  final class Viewer: UIScrollView, UIScrollViewDelegate {
    let photo = UIImageView()
    var download: (() -> Void)?
    private var previousSize = CGSize.zero
    override init(frame: CGRect) {
      super.init(frame: frame)
      delegate = self; maximumZoomScale = 4
      showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false
      photo.contentMode = .scaleAspectFit
      addSubview(photo)
      let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
      tap.numberOfTapsRequired = 2
      addGestureRecognizer(tap)
      let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
      press.minimumPressDuration = 0.48
      addGestureRecognizer(press)
    }
    @objc private func pressed(_ sender: UILongPressGestureRecognizer) {
      if sender.state == .began { download?() }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override func layoutSubviews() {
      super.layoutSubviews()
      if previousSize != bounds.size {
        previousSize = bounds.size
        zoomScale = 1; photo.frame = CGRect(origin: .zero, size: bounds.size); contentSize = bounds.size
      }
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    @objc private func toggleZoom(_ sender: UITapGestureRecognizer) {
      if zoomScale > 1 { setZoomScale(1, animated: true); return }
      let point = sender.location(in: photo)
      let size = CGSize(width: bounds.width / 2, height: bounds.height / 2)
      zoom(to: CGRect(x: point.x-size.width/2, y: point.y-size.height/2, width: size.width, height: size.height), animated: true)
    }
  }
  func makeUIView(context: Context) -> Viewer { Viewer() }
  func updateUIView(_ viewer: Viewer, context: Context) {
    viewer.photo.image = image
    viewer.download = download
  }
}

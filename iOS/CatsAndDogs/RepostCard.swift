import SwiftUI

/// Original fields are resolved by the server on each authorized read.
/// On the confirmation sheet a normal post is itself the source.
struct RepostCard: View {
  let post: Post
  var interactive = true
  @Environment(\.dynamicTypeSize) private var size

  private var name: String {
    post.originalId == nil ? post.authorName : (post.originalAuthorName ?? "原帖")
  }

  private var date: Date? {
    let time = post.originalId == nil ? post.createdAt : post.originalCreatedAt
    return time.map { Date(timeIntervalSince1970: $0) }
  }

  @ViewBuilder var body: some View {
    if interactive, let id = post.originalId {
      LocalizedPostContent(original: post.readingSource()) { display in
        NavigationLink(value: Destination.post(id, nil)) { content(display) }
          .buttonStyle(.plain)
          .accessibilityHint("查看原帖")
          .accessibilityIdentifier("original-" + post.id)
      }
    } else {
      content(post.readingSource())
    }
  }

  private func content(_ display: String) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 7) {
        Avatar(name: name, avatar: post.originalId == nil ? post.authorAvatar : post.originalAuthorAvatar, size: 25)
        Text(verbatim: name).font(.subheadline.weight(.semibold)).lineLimit(2)
          .layoutPriority(1)
        Spacer(minLength: 0)
        if let date {
          Text(date, format: .dateTime.month().day().hour().minute())
            .font(.caption).foregroundStyle(Color.mutedInk).lineLimit(2)
        }
      }
      if post.displaysArticle {
        PostBodyView.reading(post, display: display)
      } else {
        if !display.trimmed.isEmpty {
          StickerText(PostTypography.styled(display, expanded: false), compact: true)
            .font(post.displayMedia.isEmpty ? .body : .subheadline)
            .lineLimit(size.isAccessibilitySize ? 6 : (post.displayMedia.isEmpty ? 5 : 3))
            .fixedSize(horizontal: false, vertical: true)
        }
        if let media = post.displayMedia.first { cover(media) }
      }
    }
    .foregroundStyle(Color.ink).multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
    .background(post.displayMedia.isEmpty ? Color.softSurface : Color.timelineSurface, in: shape)
    .overlay(shape.strokeBorder(Color.timelineLine, lineWidth: 1))
    .contentShape(shape)
  }

  private func cover(_ media: PostAttachment) -> some View {
    Color.softSurface.aspectRatio(1.85, contentMode: .fit)
      .overlay {
        if let path = media.thumbnailPath ?? (media.kind == "image" ? media.path : nil) {
          MediaView(path: path, canRetry: false, timeline: true, cover: true)
        }
      }
      .overlay {
        if media.kind == "video" {
          Image(systemName: "play.fill").font(.headline).foregroundStyle(.white)
            .frame(width: 40, height: 40).background(.black.opacity(0.6), in: Circle())
            .accessibilityLabel("视频")
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if post.displayMedia.count > 1 {
          Label(post.displayMedia.count.formatted(), systemImage: "square.stack")
            .font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.6), in: Capsule()).padding(8)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
      .allowsHitTesting(false)
  }
}

struct RepostRow: View {
  let post: Post
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      NavigationLink(value: Destination.post(post.id, nil)) {
        HStack(spacing: 8) {
          Label("转发", systemImage: "arrow.2.squarepath")
          PostOriginLine(post: post)
        }.font(.caption.weight(.medium)).foregroundStyle(Color.mutedInk)
          .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("post-" + post.id)
      if let text = post.commentary, !text.isEmpty {
        LocalizedPostContent(original: text) { display in
          let styled = PostTypography.styled(display, expanded: false)
          if styled.runs.contains(where: { $0.link != nil }) {
            StickerText(styled).lineLimit(5)
          } else {
            NavigationLink(value: Destination.post(post.id, nil)) {
              StickerText(styled).lineLimit(5)
            }.buttonStyle(.plain)
          }
        }
      }
      RepostCard(post: post)
      OriginLabel(marker: post.aiLabel)
      if post.pendingReview { PendingReviewLabel() }
      if post.visibility == "private" {
        Label("仅自己可见", systemImage: "lock").font(.caption).foregroundStyle(Color.mutedInk)
      }
    }
  }
}

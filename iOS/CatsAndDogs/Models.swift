import Foundation
import SwiftUI

struct Publication: Decodable {
  let postCount, originalCount, repostCount: Int
  let lastPublishedAt: Double?
}
struct PublicScore: Decodable {
  let value: Double?
  let maximum, sampleCount: Int
  let description: String
  var display: String { value?.formatted(.number.precision(.fractionLength(0...1))) ?? "暂无评分" }
}
struct Person: Decodable, Identifiable {
  let id, name, bio: String
  var avatar: String?
  let email: String?
  let followingCount, followerCount: Int?
  let isFollowing, followsMe: Bool?
  let city, website: String?
  let publication: Publication?
  let score: PublicScore?
  let revision: Int?
  let profileLink: String?
  var petAffinity: PetAffinity?

  // A background read must never roll back a profile edit (or a newer
  // snapshot). Copy only the validated private projection for this account.
  mutating func updateAffinity(from snapshot: Person) -> Bool {
    guard id == snapshot.id, let next = snapshot.petAffinity, next.valid else { return false }
    if let revision, let incoming = snapshot.revision, incoming < revision { return false }
    if let current = petAffinity, current.cat == next.cat, current.dog == next.dog,
       current.samples == next.samples, current.camp == next.camp { return false }
    petAffinity = next
    return true
  }
}
struct AuthResult: Decodable {
  let token: String
  let user: Person
  let recoveryCode: String?
}
struct Recovery: Decodable { let recoveryCode: String }
struct Empty: Decodable {}
struct Revision: Decodable {
  let revision: Int
  let trendAccess: String?
}
struct Page<T: Decodable>: Decodable {
  let items: [T]
  let homeUpdates: [HomeUpdate]?
  let nextCursor: String?
  let revision: Int?
  let trendAccess: String?
}
struct Entries<T: Decodable>: Decodable { let items: [T] }
struct Message: Decodable { let message: String }
struct TicketID: Decodable { let id: String }
struct Blocked: Decodable, Identifiable {
  let id, name: String
  var avatar: String?
}
struct Ticket: Decodable, Identifiable {
  let id, text, status: String
  let reply: String?
  let createdAt: Double
}
struct PostAttachment: Codable, Identifiable, Equatable {
  let id, kind, path: String
  var thumbnailPath: String?
  var duration: Double?
  var aiLabel: String?
  var width, height: Int?
  var isGenerated: Bool { aiLabel == "ai_generated" }
}
struct Post: Decodable, Identifiable {
  let id, authorId, authorName, text, visibility: String
  let imagePath, thumbnailPath, originalId, videoPath, aiLabel: String?
  let originalAuthorId, originalAuthorName: String?
  var authorAvatar, originalAuthorAvatar: String?
  let originalCreatedAt: Double?
  let moderationStatus: String?
  var pendingReview: Bool { visibility == "public" && moderationStatus == "pending" }
  let createdAt: Double
  let likes, dislikes, myReaction, commentCount: Int
  let reactionBaseRevision, reactionRevision: Int?
  let viewCount: Int?
  let deviceModel, locationCity: String?
  let kind, layout, placement, commentary: String?
  let articleTitle, articleLead: String?
  let mediaParagraphs: [Int]?
  let version: Int?
  let attachments: [PostAttachment]?
  var containsGeneratedMedia: Bool {
    aiLabel == "ai_generated" || attachments?.contains(where: \.isGenerated) == true
  }
  var allowsRepost: Bool { visibility == "public" && !pendingReview && !containsGeneratedMedia }

  var displayMedia: [PostAttachment] {
    if let attachments { return attachments }
    guard let path = videoPath ?? imagePath else { return [] }
    return [PostAttachment(id: "legacy", kind: videoPath == nil ? "image" : "video",
                           path: path, thumbnailPath: thumbnailPath, aiLabel: aiLabel)]
  }
}
struct Comment: Decodable, Identifiable {
  let id, postId, authorId, authorName, text: String
  var authorAvatar: String?
  let parentId, audioPath: String?
  let moderationStatus: String?
  var pendingReview: Bool { moderationStatus == "pending" }
  let audioDuration: Double?
  var hasVoice: Bool { audioPath?.trimmed.isEmpty == false }
  let createdAt: Double
  let likes, dislikes, myReaction: Int
  let reactionBaseRevision, reactionRevision: Int?
}
struct Notice: Decodable, Identifiable {
  let id, kind, actorName: String
  var actorAvatar: String?
  let postId, commentId, message: String?
  let createdAt: Double
  let read: Bool
  var title: String {
    switch kind {
    case "comment": return "评论了你的帖子"
    case "reply": return "回复了评论"
    case "like": return "送了一个猫猫赞"
    case "dislike": return "送了一个狗狗赞"
    case "repost": return "转发了你的帖子"
    case "report": return "社区处理结果"
    default: return "互动更新"
    }
  }
}
struct Issue: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
struct ServiceError: Decodable, LocalizedError {
  let message: String
  let error: String?
  var attachmentIndex: Int?
  var isGeneratedMediaRejection: Bool { error == "ai_media_prohibited" && definitivelyRejected }
  var httpStatus: Int?
  var definitivelyRejected: Bool { error == "quota_exhausted" || (httpStatus.map { (400..<500).contains($0) && ![401,408,425,429].contains($0) } ?? false) }
  var errorDescription: String? { message }
}
struct ActionButton: View {
  let title: String
  var busy = false
  var disabled = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack {
        if busy { ProgressView().controlSize(.small).accessibilityHidden(true) }
        Text(title).font(.headline).multilineTextAlignment(.center)
          .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: 24)
      .contentShape(Rectangle())
    }
    .actionCapsule(prominent: true)
    .accessibilityValue(busy ? "正在处理" : "")
    .disabled(busy || disabled)
  }
}
struct InlineError: View {
  let message: String
  var body: some View {
    if !message.isEmpty {
      Label(message, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(
        Color.coral
      )
      .frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel("操作提示，" + message)
    }
  }
}
func userMessage(_ error: Error) -> String {
  if error is CancellationError { return "" }
  if let e = error as? URLError {
    switch e.code {
    case .cancelled: return ""
    case .notConnectedToInternet, .networkConnectionLost: return "网络连接中断，请恢复连接后重试。"
    case .cannotConnectToHost, .cannotFindHost, .timedOut: return "暂时无法连接服务，请确认服务地址和网络后重试。"
    default: return "网络请求失败，请重试。"
    }
  }
  if error is DecodingError { return "服务返回的数据格式有误，请稍后重试。" }
  return error.localizedDescription
}


struct PendingReviewLabel: View {
  var body: some View {
    Label("待审核，仅自己可见", systemImage: "clock")
      .font(.caption.weight(.medium)).foregroundStyle(Color.mutedInk)
  }
}

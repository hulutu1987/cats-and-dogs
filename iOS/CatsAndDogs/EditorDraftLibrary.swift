import CryptoKit
import Foundation
import SwiftUI

struct EditorAttachment: Codable, Identifiable {
  let id, kind: String
  let byteCount: Int
  let remote: PostAttachment?
  // The optional server flag follows the attachment through reordering and app restarts.
  var rejectedForGeneration: Bool?
  // Nil means the end of the article, even when the writer adds new paragraphs.
  var afterParagraph: Int?
  var isGenerated: Bool { rejectedForGeneration == true || remote?.isGenerated == true }
}

struct EditorDraft: Codable, Identifiable {
  var id = UUID().uuidString
  // Keep a single local source for switching languages, only while the result is unedited.
  var translationSource: String?
  var text = "" {
    didSet { if text != oldValue { translationSource = nil } }
  }
  var kind = "standard"
  var visibility = "public"
  var layout = "grid9"
  var articleTitle, articleLead, coverID: String?
  var placement = "after"
  var attachments: [EditorAttachment] = []
  var deviceModel: String?
  var locationCity: String?
  var cityMode: PostCityChoice.Mode?
  var publishedAt: Date?
  var cityChoice: PostCityChoice { PostCityChoice(city: locationCity, mode: cityMode) }
  var postID: String?
  var version: Int?
  var isRepost = false
  var rejectedRepost: Bool?
  var changed = false
  var updated = Date()
  var requestID = UUID().uuidString
  // Written before the request leaves the device, so a terminated app retries the identical payload.
  var awaitingReceipt: Bool?
  var submitted: Bool { awaitingReceipt == true }

  static func decode(_ data: Data) throws -> Self {
    var draft = try PropertyListDecoder().decode(Self.self, from: data)
    // Retain the request ID of an in-flight submission from a pre-74 install.
    if draft.awaitingReceipt == nil,
       let legacy = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
       legacy["attemptedCost"] != nil { draft.awaitingReceipt = true }
    return draft
  }

  var isEmpty: Bool { text.isEmpty && attachments.isEmpty && postID == nil && (articleTitle ?? "").isEmpty && (articleLead ?? "").isEmpty }
  var textLimit: Int { kind == "long" ? 20_000 : 3000 }
  var hasContent: Bool { !text.trimmed.isEmpty || !attachments.isEmpty || isRepost }
  func mediaRestriction(original: Post?) -> String? {
    if isRepost && (original?.containsGeneratedMedia ?? (rejectedRepost == true)) {
      return "原帖含 AI 生成的图片或视频，无法再次发布。请另写一篇原创动态。"
    }
    if let index = orderedMedia.firstIndex(where: \.isGenerated) {
      return "第 \(index + 1) 个附件含 AI 生成内容。请移除后继续发布。"
    }
    return nil
  }
  var title: String {
    if isArticle, let title = articleTitle?.trimmed, !title.isEmpty { return title }
    if let first = text.split(whereSeparator: \.isNewline).first { return PetSticker.excerpt(String(first), limit: 72) }
    if isRepost { return "转发" }
    if !attachments.isEmpty { return attachments.first?.kind == "video" ? "视频动态" : "图片动态" }
    return kind == "long" ? "未命名长文" : "未命名动态"
  }
  static func editing(_ post: Post) -> Self {
    var draft = Self()
    draft.postID = post.id
    draft.deviceModel = post.deviceModel
    draft.locationCity = post.locationCity
    draft.publishedAt = Date(timeIntervalSince1970: post.createdAt)
    draft.version = post.version ?? 1
    draft.isRepost = post.originalId != nil
    if draft.isRepost { draft.rejectedRepost = post.containsGeneratedMedia }
    draft.kind = draft.isRepost ? "standard" : (post.kind ?? "standard")
    draft.text = draft.isRepost ? post.commentary ?? "" : post.text
    draft.visibility = post.visibility
    draft.layout = post.layout ?? "grid"
    draft.placement = post.placement ?? "after"
    if !draft.isRepost {
      draft.attachments = post.displayMedia.map { EditorAttachment(id: $0.id, kind: $0.kind, byteCount: 0, remote: $0) }
      if draft.isArticle {
        draft.articleTitle = post.articleTitle
        draft.articleLead = post.articleLead
        if draft.attachments.first?.kind == "image" {
          draft.coverID = draft.attachments.first?.id
          for (i, point) in (post.mediaParagraphs ?? []).prefix(draft.attachments.count - 1).enumerated() {
            draft.attachments[i + 1].afterParagraph = point
          }
        }
      }
    }
    return draft
  }
}

struct PendingRepost: Codable {
  var commentary: String?
  let requestID: String
  var deviceModel: String?
  var locationCity: String?
}

@MainActor final class EditorDraftLibrary: ObservableObject {
  @Published private(set) var documents: [EditorDraft] = []
  @Published private(set) var saveError = ""
  private var folder: URL?
  private let files = FileManager.default

  func bind(namespace: String, user: String) {
    let hash = SHA256.hash(data: Data((namespace + "|" + user).utf8)).map { String(format: "%02x", $0) }.joined()
    let base = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let directory = base.appendingPathComponent("post-editor", isDirectory: true).appendingPathComponent(hash, isDirectory: true)
    guard folder != directory else { return }
    documents = []; saveError = ""; folder = directory
    do {
      try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
      var destination = directory
      var values = URLResourceValues(); values.isExcludedFromBackup = true
      try destination.setResourceValues(values)
      for manifest in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where manifest.pathExtension == "plist" {
        guard let data = try? Data(contentsOf: manifest),
              let document = try? EditorDraft.decode(data) else {
          saveError = "有一份草稿暂时无法读取，原文件已保留。"
          continue
        }
        guard UUID(uuidString: document.id) != nil, manifest.deletingPathExtension().lastPathComponent == document.id else { continue }
        documents.append(document)
      }
      documents.sort { $0.updated > $1.updated }
    } catch { saveError = "无法读取全部本机草稿，请检查设备储存空间并解锁设备。" }
  }

  var cityPreferenceKey: String { "post.autoCity." + (folder?.lastPathComponent ?? "unbound") }

  func unbind(erase: Bool) {
    if erase { UserDefaults.standard.removeObject(forKey: cityPreferenceKey) }
    if erase, let folder { try? files.removeItem(at: folder) }
    folder = nil; documents = []; saveError = ""
  }

  private func repostFile(_ source: String) -> URL? {
    guard !source.isEmpty, source.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
    return folder?.appendingPathComponent(source + ".repost")
  }
  func pendingRepost(_ source: String) throws -> PendingRepost? {
    guard let file = repostFile(source) else { throw CancellationError() }
    guard files.fileExists(atPath: file.path) else { return nil }
    return try PropertyListDecoder().decode(PendingRepost.self, from: Data(contentsOf: file))
  }
  func beginRepost(_ source: String, city: String?, commentary: String = "") throws -> PendingRepost {
    if let prior = try pendingRepost(source) { return prior }
    guard let file = repostFile(source) else { throw CancellationError() }
    let attempt = PendingRepost(commentary: commentary.isEmpty ? nil : commentary, requestID: UUID().uuidString, deviceModel: PostingDevice.model, locationCity: city)
    try PropertyListEncoder().encode(attempt).write(to: file, options: [.atomic, .completeFileProtection])
    return attempt
  }
  func endRepost(_ source: String) {
    if let file = repostFile(source) { try? files.removeItem(at: file) }
  }

  func create(kind: String = "standard") -> String {
    documents.removeAll { !$0.changed && !$0.submitted }
    var draft = EditorDraft(); draft.kind = kind; draft.deviceModel = PostingDevice.model
    documents.insert(draft, at: 0)
    return draft.id
  }

  func open(_ post: Post) -> String {
    documents.removeAll { !$0.changed && !$0.submitted }
    if let previous = documents.first(where: { $0.postID == post.id }) { return previous.id }
    let draft = EditorDraft.editing(post)
    documents.insert(draft, at: 0)
    return draft.id
  }

  func current(_ id: String) -> EditorDraft? { documents.first { $0.id == id } }

  func update(_ id: String, _ edit: (inout EditorDraft) -> Void) {
    guard var draft = current(id), !draft.submitted else { return }
    edit(&draft)
    draft.changed = true; draft.updated = Date(); draft.requestID = UUID().uuidString
    replace(draft)
  }

  func setCity(_ choice: PostCityChoice, for id: String) {
    guard var draft = current(id), draft.postID == nil, !draft.submitted,
          draft.cityChoice != choice else { return }
    draft.locationCity = choice.city
    draft.cityMode = choice.mode
    draft.requestID = UUID().uuidString
    // Location alone should never create an empty draft or reorder the drafts list.
    if draft.changed { replace(draft) }
    else if let index = documents.firstIndex(where: { $0.id == id }) { documents[index] = draft }
  }

  @discardableResult func markAttempt(_ id: String, pending: Bool) -> Bool {
    guard var draft = current(id) else { return false }
    if draft.postID == nil, draft.deviceModel == nil, !draft.submitted, pending {
      draft.deviceModel = PostingDevice.model
    }
    draft.awaitingReceipt = pending
    return replace(draft)
  }

  func rejectGeneratedMedia(_ id: String, index: Int?) {
    guard var draft = current(id) else { return }
    draft.awaitingReceipt = false
    if draft.isRepost {
      draft.rejectedRepost = true
    } else if let index = index ?? (draft.attachments.count == 1 ? 0 : nil),
              draft.orderedMedia.indices.contains(index),
              let stored = draft.attachments.firstIndex(where: { $0.id == draft.orderedMedia[index].id }) {
      draft.attachments[stored].rejectedForGeneration = true
    }
    replace(draft)
  }

  // Each manifest is small. Complete it before returning from an edit or allowing a network submission.
  @discardableResult private func replace(_ draft: EditorDraft) -> Bool {
    guard let index = documents.firstIndex(where: { $0.id == draft.id }), let folder else { return false }
    documents[index] = draft
    do {
      let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
      try encoder.encode(draft).write(to: folder.appendingPathComponent(draft.id + ".plist"), options: [.atomic, .completeFileProtection])
      saveError = ""
      return true
    } catch {
      saveError = "草稿暂时只保存在当前页面。请释放设备空间后重试。"
      return false
    }
  }

  func retrySave(_ id: String) {
    if let draft = current(id) { replace(draft) }
  }

  func attach(_ data: Data, kind: String, to id: String, asCover: Bool = false, afterParagraph: Int? = nil) throws {
    try storeMedia(data, kind: kind, draftID: id, replacing: nil, asCover: asCover, afterParagraph: afterParagraph)
  }

  func applyPhoto(_ data: Data, replacing item: EditorAttachment, in id: String) throws {
    guard let draft = current(id), item.kind == "image", !item.isGenerated,
          draft.attachments.contains(where: { $0.id == item.id && $0.kind == "image" && !$0.isGenerated })
    else { throw Issue(message: "此图片不可编辑。") }
    try storeMedia(data, kind: "image", draftID: id, replacing: item, asCover: draft.coverID == item.id,
                   afterParagraph: item.afterParagraph)
  }

  // Write a new file first. A failed save must leave the previous image and manifest usable.
  private func storeMedia(_ data: Data, kind: String, draftID id: String, replacing item: EditorAttachment?,
                          asCover: Bool, afterParagraph: Int?) throws {
    guard let folder, var draft = current(id), !draft.submitted else { throw CancellationError() }
    guard !data.isEmpty, ["image","video"].contains(kind) else { throw Issue(message: "无法读取所选文件。") }
    if asCover && kind != "image" { throw Issue(message: "请用照片作为封面。") }
    let previous = item ?? (asCover ? draft.cover : nil)
    guard previous != nil || (asCover ? draft.attachments.count < 9 : draft.availableSlots > 0) else {
      throw Issue(message: draft.isArticle ? "长文可添加 1 张封面和 8 个正文附件。" : "每篇最多可放 9 个附件。")
    }
    let size = draft.attachments.reduce(0) { $0 + $1.byteCount } - (previous?.byteCount ?? 0)
    guard data.count + size <= 24 * 1024 * 1024 else { throw Issue(message: "附件总大小最多为 24 MiB。") }
    let fresh = EditorAttachment(id: UUID().uuidString, kind: kind, byteCount: data.count, remote: nil,
                                 afterParagraph: afterParagraph)
    if let previous, let index = draft.attachments.firstIndex(where: { $0.id == previous.id }) {
      draft.attachments[index] = fresh
    } else if asCover { draft.attachments.insert(fresh, at: 0) }
    else { draft.attachments.append(fresh) }
    if asCover { draft.coverID = fresh.id }
    let path = file(fresh, draft: id, in: folder)
    try data.write(to: path, options: [.atomic, .completeFileProtection])
    draft.changed = true; draft.updated = Date(); draft.requestID = UUID().uuidString
    guard let old = current(id) else { throw CancellationError() }
    guard replace(draft) else {
      if let index = documents.firstIndex(where: { $0.id == id }) { documents[index] = old }
      try? files.removeItem(at: path)
      throw Issue(message: saveError)
    }
    if let previous, previous.remote == nil { try? files.removeItem(at: file(previous, draft: id, in: folder)) }
  }

  private func file(_ item: EditorAttachment, draft: String, in folder: URL) -> URL {
    folder.appendingPathComponent(draft + "." + item.id + ".media")
  }
  func data(_ item: EditorAttachment, draft: String) throws -> Data {
    guard let folder, item.remote == nil, UUID(uuidString: item.id) != nil, UUID(uuidString: draft) != nil else {
      throw Issue(message: "无法读取草稿附件。")
    }
    return try Data(contentsOf: file(item, draft: draft, in: folder), options: .mappedIfSafe)
  }
  func remove(_ item: EditorAttachment, from id: String) {
    guard let draft = current(id), !draft.submitted, draft.attachments.contains(where: { $0.id == item.id }) else { return }
    update(id) {
      $0.attachments.removeAll { $0.id == item.id }
      if $0.coverID == item.id { $0.coverID = nil }
    }
    if saveError.isEmpty, let folder, item.remote == nil { try? files.removeItem(at: file(item, draft: id, in: folder)) }
  }
  func discard(_ id: String) {
    guard let folder, UUID(uuidString: id) != nil else { return }
    do {
      let manifest = folder.appendingPathComponent(id + ".plist")
      if files.fileExists(atPath: manifest.path) { try files.removeItem(at: manifest) }
      documents.removeAll { $0.id == id }
      for item in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      where item.lastPathComponent.hasPrefix(id + ".") && item.pathExtension == "media" { try files.removeItem(at: item) }
      saveError = ""
    } catch { saveError = "清理本机草稿失败，请重试。" }
  }
  func close(_ id: String) {
    guard let d = current(id) else { return }
    if (d.isEmpty || !d.changed) && !d.submitted { discard(id) } else { retrySave(id) }
  }

  func migrate(_ legacy: PostDraft) -> Bool {
    guard !legacy.text.isEmpty || legacy.image != nil || legacy.video != nil else { return true }
    guard let folder else { return false }
    // A previous launch may already have saved the new manifest before clearing the old one.
    let id = UUID(uuidString: legacy.requestID)?.uuidString ?? UUID().uuidString
    if current(id) != nil { return true }
    var draft = EditorDraft()
    draft.id = id; draft.requestID = legacy.requestID; draft.text = legacy.text
    draft.visibility = legacy.visibility; draft.changed = true
    do {
      for (kind, optionalBytes) in [("image", legacy.image), ("video", legacy.video)] {
        guard let bytes = optionalBytes else { continue }
        let item = EditorAttachment(id: UUID().uuidString, kind: kind, byteCount: bytes.count, remote: nil)
        try bytes.write(to: file(item, draft: id, in: folder), options: [.atomic, .completeFileProtection])
        draft.attachments.append(item)
      }
      documents.insert(draft, at: 0)
      guard replace(draft) else {
        documents.removeAll { $0.id == id }
        throw CocoaError(.fileWriteUnknown)
      }
      return true
    } catch {
      for item in draft.attachments { try? files.removeItem(at: file(item, draft: id, in: folder)) }
      saveError = "旧版草稿暂时无法迁移，请检查设备的可用空间。"
      return false
    }
  }
}

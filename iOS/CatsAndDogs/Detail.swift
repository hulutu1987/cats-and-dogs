import SwiftUI

struct ReportTarget: Identifiable {
  let post: String?
  let comment: String?
  var userId: String?
  var profileToken: String?
  var id: String { [userId, profileToken, post, comment].compactMap { $0 }.joined(separator: "/") }

}
struct ReportView: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  let target: ReportTarget
  @State private var receipt: String?
  @State private var reason = "垃圾信息"
  @State private var details = ""
  @State private var error = ""
  @State private var busy = false
  private var reasons: [String] {
    var choices = ["垃圾信息", "骚扰或辱骂", "不适宜内容", "侵权"]
    if target.post != nil && target.comment == nil {
      choices.append("疑似 AI 生成图片或视频")
    }
    return choices + ["其他"]
  }
  var body: some View {
    NavigationStack {
      Form {
        if let receipt {
          Section("举报已提交") {
            LabeledContent("回执编号", value: receipt).accessibilityIdentifier("report-receipt")
            Text("处理结果将显示在互动通知中。如需补充说明，可在「我 → 设置 → 权益与客服」提供回执编号。")
          }
        } else {
        Picker("举报原因", selection: $reason) {
          ForEach(reasons, id: \.self) { Text($0) }
        }
        TextField("补充说明（选填）", text: $details, axis: .vertical).lineLimit(2...6)
        InlineError(message: error)
        ActionButton(title: "提交举报", busy: busy) {
          Task {
            guard !busy else { return }
            busy = true
            defer { busy = false }
            var body = [
              "reason": reason + (details.trimmed.isEmpty ? "" : " · " + details.trimmed),
            ]
            body["postId"] = target.post
            body["userId"] = target.userId
            body["profileToken"] = target.profileToken
            body["commentId"] = target.comment
            do {
              let saved: TicketID = try await store.api.call("reports", "POST", body)
              receipt = saved.id
            } catch { self.error = userMessage(error) }
          }
        }
        }
      }.navigationTitle("举报内容").toolbar {
        Button(receipt == nil ? "关闭" : "完成") { dismiss() }.disabled(busy)
      }
    }
  }
}
struct DetailView: View {
  @Environment(\.interestPalette) private var palette
  let id: String
  let target: String?
  var opensReplies = false
  @State private var composing = false
  @StateObject private var formatting = TextFormatting()
  @State private var firstFocus = true
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var post: Post?
  @State private var comments = [Comment]()
  @State private var cursor: String?
  @State private var text = ""
  @State private var audio: Data?
  @StateObject private var voiceCapture = VoiceCapture()
  private var voiceBusy: Bool { voiceCapture.preparing || voiceCapture.recording }
  @State private var requestID = UUID().uuidString
  @State private var parentID: String?
  @State private var parentName: String?
  @State private var restoredDraft = false
  @State private var report: ReportTarget?
  @State private var pendingDelete: String?
  @State private var error = ""
  @State private var loadError = ""
  @State private var feedback = ""
  @State private var busy = false
  @State private var renderedGeneration = -1
  @State private var loadTicket = UUID()
  @State private var loaded = false
  private var awaitingRefresh: Bool { post != nil && renderedGeneration != store.changeCount }
  private var canSubmit: Bool {
    post?.pendingReview == false && !awaitingRefresh && !store.rechecking
      && store.authorizationError.isEmpty && !busy && !voiceBusy && !formatting.interacting
      && (!text.trimmed.isEmpty || audio != nil) && text.trimmed.unicodeScalars.count <= 1000
  }
  var base: String { "posts/" + id }
  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let post {
            VStack(alignment: .leading, spacing: 12) {
              HStack {
                Button {
                  store.navigate(.author(post.authorId, post.id))
                } label: {
                  HStack {
                    Avatar(name: post.authorName, avatar: post.authorAvatar)
                    Text(post.authorName).bold()
                  }
                }.buttonStyle(.plain)
                Spacer()
                PostShareButton(post: post)
                menu(post)
              }
              PostOriginLine(post: post)
              if let commentary = post.commentary, !commentary.isEmpty {
                LocalizedPostContent(original: commentary) { display in
                  StickerText(PostTypography.styled(display, expanded: true)).textSelection(.enabled)
                }
              }
              if post.originalId != nil {
                RepostCard(post: post)
              } else {
                LocalizedPostContent(original: post.readingSource(expanded: true)) { display in
                  PostBodyView.reading(post, display: display, expanded: true)
                }
              }
              if post.pendingReview { PendingReviewLabel() }
              OriginLabel(marker: post.aiLabel)
            }.measuredForReading(post: post, reader: store.me?.id)
            HStack(spacing: 12) {
              Button {
                composing = true
              } label: {
                ActionGlyph(symbol: "bubble.left", value: post.commentCount)
              }.disabled(post.pendingReview).accessibilityLabel("写评论")
              Button {
                store.repostPrompt = post
              } label: {
                ActionGlyph(
                  symbol: store.sentReposts.contains(post.id) ? "checkmark" : "arrow.2.squarepath",
                  selected: store.sentReposts.contains(post.id))
              }.disabled(!post.allowsRepost || store.submittingReposts.contains(post.id))
                .accessibilityLabel("转发")
              reaction(value: 1, selected: post.myReaction, count: post.likes, path: nil)
              reaction(value: -1, selected: post.myReaction, count: post.dislikes, path: nil)
            }.buttonStyle(.plain).disabled(busy)
            if !feedback.isEmpty { Text(feedback).foregroundStyle(Color.fern).font(.footnote) }
            if let views = post.viewCount {
              Label("近30天浏览 \(views)", systemImage: "eye").font(.caption).foregroundStyle(
                .secondary)
            }
            Divider()
            Text("评论 · \(post.commentCount)").font(.headline)
            if comments.isEmpty { Text("还没有评论").foregroundStyle(.secondary).font(.subheadline) }
            ForEach(comments) { comment in row(comment).id(comment.id) }
            if cursor != nil {
              Button("加载更多评论") { perform(refresh: false) { try await loadMore() } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
          } else if (!loaded || renderedGeneration != store.changeCount) && loadError.isEmpty {
            ProgressView("读取帖子…").frame(maxWidth: .infinity)
          } else {
            ContentUnavailableView(
              "帖子或评论暂不可用", systemImage: "doc.text.magnifyingglass", description: Text(loadError))
            Button("重新加载", systemImage: "arrow.clockwise") { Task { await load() } }
              .buttonStyle(.bordered).buttonBorderShape(.capsule).frame(maxWidth: .infinity)
          }
        }.padding(18).frame(maxWidth: 700).frame(maxWidth: .infinity)
          // Keep reaction views mounted so onChange can compare the verified counts.
          // Neither the old content nor its controls may be exposed during the read.
          .opacity(awaitingRefresh ? 0 : 1)
          .disabled(awaitingRefresh)
          .allowsHitTesting(!awaitingRefresh)
          .accessibilityHidden(awaitingRefresh)
      }.monitorReading(
        active: store.visibleRoute == (opensReplies ? .discussion(id) : .post(id, target))
          && !awaitingRefresh && report == nil && pendingDelete == nil
      )
      .background(Color.timelineSurface)
      .overlay { if awaitingRefresh { ProgressView("读取帖子…") } }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let post, !post.pendingReview { inputBar }
      }
      .navigationTitle("帖子详情").navigationBarTitleDisplayMode(.inline)
      .task(id: "\(id)-\(store.changeCount)-\(store.remoteContentReady)") {
        guard store.remoteContentReady else { return }
        if !restoredDraft {
          let draft = store.commentDraft(id)
          text = draft.text
          audio = draft.audio
          parentID = draft.parentID
          parentName = draft.parentName
          requestID = draft.requestID
          restoredDraft = true
        }
        let firstLoad = !loaded
        if firstLoad { store.api.prepareForPublishing() }
        await load()
        guard !Task.isCancelled, !awaitingRefresh else { return }
        if opensReplies, firstFocus, post != nil {
          firstFocus = false
          composing = true
        }
        if firstLoad, let target, comments.contains(where: { $0.id == target }) {
          reader.scrollTo(target, anchor: .center)
        }
      }
    }.sheet(item: $report) { ReportView(target: $0) }
      .confirmationDialog(
        "确认删除内容？",
        isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
      ) {
        Button("删除", role: .destructive) {
          guard let deletion = pendingDelete else { return }
          pendingDelete = nil
          perform {
            let _: Empty = try await store.api.call(deletion, "DELETE")
            if deletion == base {
              post = nil
              dismiss()
            }
          }
        }
      }
  }
  @ViewBuilder private func menu(_ post: Post) -> some View {
    Menu {
      if post.authorId == store.me?.id {
        if post.originalId == nil {
          Button(post.visibility == "public" ? "改为仅自己可见" : "改为公开可见",
                 systemImage: post.visibility == "public" ? "lock" : "globe.asia.australia") {
            perform {
              let _: Post = try await store.api.call(
                base, "PATCH", ["visibility": post.visibility == "public" ? "private" : "public"])
            }
          }
        }
        Button("删除帖子", systemImage: "trash", role: .destructive) { pendingDelete = base }
      } else {
        Button("举报帖子", systemImage: "flag") { report = .init(post: id, comment: nil) }
      }
    } label: {
      Image(systemName: "ellipsis").foregroundStyle(Color.mutedInk).frame(width: 44, height: 44)
    }.accessibilityLabel("帖子操作")
  }
  private func row(_ item: Comment) -> some View {
    HStack(alignment: .top, spacing: 10) {
      VStack(spacing: 4) {
        Button {
          store.navigate(.author(item.authorId, id))
        } label: {
          Avatar(name: item.authorName, avatar: item.authorAvatar, size: 32).tapTarget()
        }
        .buttonStyle(.plain).accessibilityLabel("查看" + item.authorName + "的主页")
        if item.parentId != nil {
          Rectangle().fill(Color.timelineLine).frame(width: 1).accessibilityHidden(true)
        }
      }.frame(width: 44)
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Button { store.navigate(.author(item.authorId, id)) } label: {
            Text(verbatim: item.authorName).font(.subheadline.bold()).tapTarget()
          }
          if item.parentId != nil {
            Label("回复", systemImage: "arrowshape.turn.up.left").font(.caption).foregroundStyle(
              .secondary)
          }
          Spacer()
          Timestamp(value: item.createdAt)
        }
        if item.pendingReview { PendingReviewLabel() }
        if let parentID = item.parentId, let parent = comments.first(where: { $0.id == parentID }) {
          StickerText("回复 " + parent.authorName + " · " + (parent.hasVoice ? "[语音]" : parent.text), compact: true).lineLimit(1).font(.caption)
            .foregroundStyle(
              .secondary)
        }
        CommentContent(comment: item)
        HStack(spacing: 6) {
          reaction(value: 1, selected: item.myReaction, count: item.likes, path: item.id)
          reaction(value: -1, selected: item.myReaction, count: item.dislikes, path: item.id)
          Button {
            parentID = item.id
            parentName = item.authorName
            edited()
            composing = true
          } label: {
            Text("回复").fontWeight(.medium).tapTarget()
          }.disabled(item.pendingReview)
          Spacer(minLength: 0)
          Menu {
            if store.me?.id == item.authorId {
              Button("删除评论", systemImage: "trash", role: .destructive) { pendingDelete = base + "/comments/" + item.id }
            } else {
              Button("举报评论", systemImage: "flag") { report = .init(post: id, comment: item.id) }
            }
          } label: {
            Image(systemName: "ellipsis").tapTarget()
          }.accessibilityLabel("评论操作")
        }.font(.footnote).disabled(busy)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
      .background(target == item.id ? palette.wash.opacity(item.hasVoice ? 0.45 : 1) : Color.timelineSurface)
      .overlay(alignment: .bottom) { Hairline() }
  }
  private func reaction(value: Int, selected: Int, count: Int, path: String?) -> some View {
    let pet: PetKind = value == 1 ? .cat : .dog
    return Button {
      perform(refresh: false) {
        let payload = ["value": selected == value ? 0 : value]
        let generation = store.changeCount
        if let path {
          let result: Comment = try await store.api.call(
            base + "/comments/" + path + "/reaction", "PUT", payload)
          if generation == store.changeCount, let index = comments.firstIndex(where: { $0.id == result.id }) {
            comments[index] = result
            store.acceptReaction(base: result.reactionBaseRevision, result: result.reactionRevision)
          }
        } else {
          let result: Post = try await store.api.call(base + "/reaction", "PUT", payload)
          if generation == store.changeCount {
            post = result
            store.applyPostUpdate(result)
            store.acceptReaction(base: result.reactionBaseRevision, result: result.reactionRevision)
          }
        }
        if generation != store.changeCount { await load() }
        UISelectionFeedbackGenerator().selectionChanged()
      }
    } label: {
      SentimentGlyph(kind: pet, selected: selected == value, count: count)
    }
    .petAction(pet, selected: selected == value, count: count, id: path ?? id, comment: path != nil)
  }
  private var inputBar: some View {
    VStack(alignment: .leading, spacing: 6) {
      Hairline()
      if let parentName {
        HStack {
          Text("回复 " + parentName).font(.caption).foregroundStyle(Color.accentInk)
            .opacity(awaitingRefresh ? 0 : 1).accessibilityHidden(awaitingRefresh)
          Spacer()
          Button {
            parentID = nil
            self.parentName = nil
            edited()
          } label: {
            Label("取消回复", systemImage: "xmark").labelStyle(.iconOnly).tapTarget()
          }.font(.caption.weight(.semibold))
        }.padding(.horizontal, 16)
      }
      if voiceBusy || audio != nil {
        HStack(spacing: 8) {
          if let audio { VoicePlayback(data: audio) }
          VoiceCaptureStatus(capture: voiceCapture)
          Spacer(minLength: 0)
          if audio != nil {
            Button(role: .destructive) {
              self.audio = nil
              edited()
            } label: {
              Label("移除语音", systemImage: "trash").labelStyle(.iconOnly).tapTarget()
            }
          }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(minHeight: 44).padding(.horizontal, 14)
      }
      HStack(alignment: .center, spacing: 8) {
        let hint = parentID == nil ? "写下评论…" : "写下回复…"
        ZStack(alignment: .leading) {
          if text.isEmpty {
            Text(hint).foregroundStyle(Color.mutedInk).lineLimit(1)
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
          }
          EditorTextView(text: messageBinding, control: formatting, placeholder: hint,
                         allowWriting: store.languagePreferences.useWriting, identifier: "comment-text",
                         comment: true, focus: $composing)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 44)
        .background(Color.softSurface, in: RoundedRectangle(cornerRadius: 22))
        StickerButton(control: formatting, limit: 1000, comment: true)
          .disabled(busy || voiceBusy || formatting.interacting)
        VoiceCaptureControl(
          text: messageBinding,
          audio: Binding(
            get: { audio },
            set: {
              audio = $0
              edited()
            }), capture: voiceCapture)
        Button {
          guard canSubmit else { return }
          // Commit the IME candidate before freezing the request and its draft identity.
          if let editor = formatting.editor, editor.markedTextRange != nil {
            editor.unmarkText()
            messageBinding.wrappedValue = editor.source
          }
          guard canSubmit else { return }
          let submittedID = requestID
          let submittedText = text
          var payload = ["requestId": submittedID, "text": submittedText.trimmed]
          payload["parentId"] = parentID
          payload["audioBase64"] = audio?.base64EncodedString()
          store.flushDrafts()
          perform {
            let saved: Comment = try await store.api.call(base + "/comments", "POST", payload)
            if requestID == submittedID, !formatting.interacting, !voiceBusy,
              formatting.editor?.markedTextRange == nil,
              (formatting.editor?.source ?? submittedText) == submittedText {
              // UIKit can end editing before the next SwiftUI update and echo the old text back.
              formatting.editor?.render("")
              text = ""
              audio = nil
              parentID = nil
              parentName = nil
              edited()
              store.flushDrafts()
              composing = false
            }
            feedback = saved.pendingReview ? "评论待审核，仅自己可见" : "评论已发表"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if !comments.contains(where: { $0.id == saved.id }) { comments.append(saved) }
          }
        } label: {
          Image(systemName: "arrow.up")
        }
        .buttonStyle(CommentActionStyle(prominent: true))
        .disabled(!canSubmit)
        .accessibilityLabel(
          parentID == nil ? "发表评论" : "发表回复"
        )
        .accessibilityIdentifier("comment-submit")
      }.padding(.horizontal, 14).padding(.vertical, 3)
      if text.trimmed.unicodeScalars.count > 1000 {
        InlineError(message: "评论最多 1000 字，请缩短后再发送。").padding(.horizontal, 14)
      }
      if !error.isEmpty { InlineError(message: error).padding(.horizontal, 14) }
    }.padding(.bottom, 5).frame(maxWidth: 700).frame(maxWidth: .infinity).background(
      Color.timelineSurface)
  }
  private var messageBinding: Binding<String> {
    Binding(
      get: { text },
      set: {
        guard text != $0 else { return }
        text = $0
        edited()
      })
  }
  private func edited() {
    requestID = UUID().uuidString
    store.saveCommentDraft(
      CommentDraft(
        text: text, audio: audio, parentID: parentID, parentName: parentName, requestID: requestID),
      for: id)
  }
  private func perform(refresh: Bool = true, _ block: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = ""
    Task {
      defer { busy = false }
      do {
        try await block()
        if refresh {
          await store.refresh(force: true)
          await load()
        }
      } catch {
        self.error = userMessage(error)
        if error is ServiceError { await load() }
      }
    }
  }
  private func load() async {
    let generation = store.changeCount
    let ticket = UUID()
    loadTicket = ticket
    do {
      async let detail: Post = store.api.call(base)
      async let page: Page<Comment> = store.api.call(base + "/comments")
      let (item, list) = try await (detail, page)
      var rows = list.items
      if let target, !rows.contains(where: { $0.id == target }) {
        let focus: Comment = try await store.api.call(base + "/comments/" + target)
        rows.append(focus)
      }
      try Task.checkCancellation()
      guard generation == store.changeCount, ticket == loadTicket else { return }
      renderedGeneration = generation
      store.openedHomePost(item)
      post = item
      comments = rows
      cursor = list.nextCursor
      loadError = ""
      loaded = true
    } catch {
      guard !Task.isCancelled, generation == store.changeCount, ticket == loadTicket else { return }
      post = nil
      comments = []
      loadError = userMessage(error)
      loaded = true
      if let serviceError = error as? ServiceError, serviceError.error == "not_found" {
        text = ""
        audio = nil
        parentID = nil
        parentName = nil
        edited()
      }
    }
  }
  private func loadMore() async throws {
    guard let cursor else { return }
    let generation = store.changeCount
    let ticket = loadTicket
    let page: Page<Comment> = try await store.api.call(
      base + "/comments", query: [.init(name: "cursor", value: cursor)])
    guard generation == store.changeCount, ticket == loadTicket, cursor == self.cursor else { return }
    let ids = Set(comments.map(\.id))
    comments += page.items.filter { !ids.contains($0.id) }
    comments.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    self.cursor = page.nextCursor
  }
}

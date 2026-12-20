import AVFoundation
import PhotosUI
import SwiftUI

struct ComposerView: View {
  var draftID: String?
  @EnvironmentObject private var library: EditorDraftLibrary
  @State private var active: String?
  @State private var awaitingReview = false
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      if let id = active, let draft = library.current(id) {
        EditorCanvas(draft: draft) { pending in
          library.discard(id)
          if pending { awaitingReview = true } else { dismiss() }
        }
      }
      else { ProgressView() }
    }
    .onAppear {
      guard active == nil else { return }
      active = draftID ?? library.documents.filter { $0.postID == nil && $0.changed }.max { $0.updated < $1.updated }?.id ?? library.create()
    }
    .onDisappear { if let active, let current = library.current(active), current.changed { library.retrySave(active) } }
    .alert("待审核，仅自己可见", isPresented: $awaitingReview) {
      Button("完成") { dismiss() }
    } message: { Text("审核结果可在互动通知中查看。") }
  }
}

private struct EditorCanvas: View {
  @Environment(\.interestPalette) private var palette
  let draft: EditorDraft
  let didSave: (Bool) -> Void
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var library: EditorDraftLibrary
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.dismiss) private var dismiss
  @StateObject private var formatting = TextFormatting()
  @State private var choice: PhotosPickerItem?
  @State private var coverChoice: PhotosPickerItem?
  @State private var activePhoto: EditorAttachment?
  @State private var choices: [PhotosPickerItem] = []
  @State private var camera = false
  @State private var locating = false
  @State private var preparing = false
  @State private var working = false
  @State private var error = ""
  @State private var preview = false
  @State private var quote: PublishingQuote?
  @State private var writingUnavailable = false
  @State private var translation: EditorTranslationRequest?
  @State private var showMediaRejection = false
  @State private var mediaRejection = ""
  @State private var conflict: Post?
  @State private var quotedOriginal: Post?
  @State private var completed = false
  private var toolLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
      : AnyLayout(HStackLayout(spacing: 8))
  }
  private var limit: Int { draft.textLimit }
  private var size: Int { draft.text.trimmed.unicodeScalars.count }
  private var locked: Bool { working || preparing || draft.submitted }
  private var restriction: String? { draft.mediaRestriction(original: quotedOriginal) }
  private func value<T: Equatable>(_ field: WritableKeyPath<EditorDraft, T>) -> Binding<T> {
    Binding(get: { library.current(draft.id)?[keyPath: field] ?? draft[keyPath: field] },
            set: { new in
              guard library.current(draft.id)?[keyPath: field] != new else { return }
              library.update(draft.id) { $0[keyPath: field] = new }
            })
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        HStack(alignment: .center, spacing: 10) {
          Avatar(name: store.me?.name ?? "", avatar: store.me?.avatar, size: 42)
          VStack(alignment: .leading, spacing: 4) {
            Text(store.me?.name ?? "").font(.headline)
            Menu {
              Picker("可见范围", selection: value(\.visibility)) {
                Text("所有人可见").tag("public"); Text("仅自己可见").tag("private")
              }
            } label: {
              Label(draft.visibility == "public" ? "所有人可见" : "仅自己可见",
                    systemImage: draft.visibility == "public" ? "globe.asia.australia" : "lock")
                .font(.subheadline.weight(.medium)).tapTarget()
            }.disabled(locked)
          }
          Spacer()
          if !draft.isRepost {
            Picker("贴文类型", selection: Binding(get: { draft.kind }, set: { kind in
              library.update(draft.id) { $0.changeKind(kind) }
            })) {
              Text("动态").tag("standard"); Text("长文").tag("long")
            }.pickerStyle(.menu).buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(locked || draft.postID != nil)
          }
        }
        if draft.postID == nil {
          PostOriginPicker(
            choice: Binding(get: { library.current(draft.id)?.cityChoice ?? draft.cityChoice },
                            set: { library.setCity($0, for: draft.id) }),
            locating: $locating, preferenceKey: library.cityPreferenceKey
          ).disabled(locked)
        } else {
          PostOriginLine(model: draft.deviceModel, city: draft.locationCity, date: draft.publishedAt)
        }
        if draft.isRepost {
          Text("转发附言").font(.subheadline.weight(.semibold))
        }
        if draft.isArticle {
          ArticleHeaderEditor(draft: draft, coverChoice: $coverChoice, edit: editPhoto).disabled(locked)
        }
        let hint = draft.isRepost ? "写下转发附言…" : (draft.kind == "long" ? "开始写长文…" : "分享你的见闻…")
        ZStack(alignment: .topLeading) {
          if draft.text.isEmpty { Text(hint).foregroundStyle(Color.mutedInk).padding(.top, 8).accessibilityHidden(true) }
          EditorTextView(text: value(\.text), control: formatting, placeholder: hint, allowWriting: store.languagePreferences.useWriting && !locked).disabled(locked)
        }
        EditableLinks(text: value(\.text), formatting: formatting).disabled(locked || formatting.interacting)
        toolLayout {
          HStack(spacing: 0) {
            StickerButton(control: formatting, limit: limit).disabled(formatting.interacting)
            ForEach(PostFormat.allCases) { style in
              Button { formatting.apply(style) } label: {
                Image(systemName: style.icon).dynamicTypeSize(...DynamicTypeSize.xxxLarge).tapTarget()
              }
              .accessibilityLabel(style.title).accessibilityIdentifier("format-" + style.rawValue)
            }
          }
          .padding(.horizontal, 4).foregroundStyle(Color.ink)
          .background(Color.softSurface, in: Capsule())
          if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
          Text("\(size)/\(limit)").font(.caption2.monospacedDigit())
            .foregroundStyle(size > limit ? Color.coral : Color.mutedInk)
        }.disabled(locked)
        if #available(iOS 17.4, *), store.languagePreferences.useTranslation || draft.translationSource != nil {
          EditorTranslationBar(draft: draft, formatting: formatting, request: $translation)
            .disabled(locked || formatting.interacting)
        }
        if store.languagePreferences.useWriting {
          if TextFormatting.systemSupported {
            Button {
              if !formatting.showWritingTools() { writingUnavailable = true }
            } label: { Label("Apple Intelligence 写作工具", systemImage:"wand.and.stars").frame(minHeight:44) }
              .disabled(locked || formatting.interacting || translation != nil || draft.text.trimmed.isEmpty).accessibilityIdentifier("editor-writing-tools")
              .accessibilityHint("用系统工具校对、改写或调整语气。未选择文字时使用全文。")
          } else {
            Text("此设备当前无法使用 Apple Intelligence 写作工具。").font(.caption).foregroundStyle(.secondary)
              .accessibilityIdentifier("editor-writing-unavailable")
          }
        }
        Hairline()
        if !draft.isRepost { attachments }
        if let original = quotedOriginal, draft.isRepost {
          RepostCard(post: original, interactive: false)
        }
        if let restriction { InlineError(message: restriction) }
        if draft.changed, let issue = draft.articleIssue {
          Text(issue).font(.footnote).foregroundStyle(Color.mutedInk).accessibilityIdentifier("article-requirement")
        }
        Button {
          endInput()
          preview = true
        } label: {
          Label("预览发布效果", systemImage: "eye").frame(maxWidth: .infinity)
        }
        .actionCapsule(prominent: false)
        .disabled(!draft.hasContent || draft.articleIssue != nil || preparing || formatting.interacting || translation != nil).accessibilityIdentifier("editor-preview")
        if !draft.submitted && restriction == nil {
          if draft.postID != nil {
            Text("修改不占发布次数").font(.footnote).foregroundStyle(.secondary)
          } else if let quote, quote.kind == draft.kind {
            if quote.allowed {
              Text(quote.allowance + " · " + quote.resetDescription).font(.footnote).foregroundStyle(.secondary)
            } else {
              InlineError(message: quote.exhausted + "可继续编辑并保存草稿。")
              Button("刷新发布次数") { Task { await loadQuote() } }
            }
          }
        }
        if draft.submitted && !working {
          Text("上次提交尚未取得回执，请核对发布结果。").font(.footnote).foregroundStyle(.secondary)
        }
        if !library.saveError.isEmpty {
          InlineError(message: library.saveError)
          Button("重试保存草稿") { library.retrySave(draft.id) }
        } else if draft.changed {
          Label("已保存到本机草稿", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
        }
        InlineError(message: error)
      }.padding(18).frame(maxWidth: 660).frame(maxWidth: .infinity)
    }.scrollDismissesKeyboard(.interactively).background(Color.timelineSurface)
      .navigationTitle(draft.postID != nil ? "编辑贴文" : (draft.kind == "long" ? "写长文" : "发布动态"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { library.close(draft.id); dismiss() }.disabled(working || formatting.interacting) }
        ToolbarItem(placement: .confirmationAction) {
          Button(draft.submitted && !working ? "核对发布" : (working ? "提交中…" : draft.postID == nil ? "发布" : "保存修改")) {
            Task { await prepareSubmission() }
          }.buttonStyle(.borderedProminent).tint(palette.fill).foregroundStyle(palette.onFill)
            .disabled(working || preparing || locating || formatting.interacting || translation != nil || !draft.hasContent || size > limit || draft.articleIssue != nil ||
                      (draft.postID != nil && !draft.changed) || (restriction != nil && !draft.submitted))
            .accessibilityIdentifier("compose-submit")
        }
      }.interactiveDismissDisabled(working || formatting.interacting)
      .task(id: draft.kind) { store.api.prepareForPublishing(); await loadQuote() }
      .task(id: draft.postID) {
        if draft.isRepost, let id = draft.postID { quotedOriginal = try? await store.api.call("posts/" + id) }
      }
      .task(id: coverChoice) {
        if let coverChoice { await importItems([coverChoice], asCover: true); self.coverChoice = nil }
      }
      .fullScreenCover(item: $activePhoto) { item in DraftPhotoEditor(draftID: draft.id, item: item) }
      .task(id: choice) { if let choice { await importItems([choice]); self.choice = nil } }
      .task(id: choices) { if !choices.isEmpty { await importItems(choices); choices = [] } }
      .sheet(isPresented: $preview) { EditorPreview(draft: draft, original: quotedOriginal) }
      .sheet(item: $conflict) { latest in conflictPage(latest) }
      .fullScreenCover(isPresented: $camera) { CameraView { receiveCamera($0) }.ignoresSafeArea() }
      .alert("写作工具当前不可用", isPresented:$writingUnavailable) {
        Button("好", role:.cancel) {}
      } message: { Text("请检查设备语言及 Apple Intelligence 设置。你可以继续手动编辑。") }
      .alert("未发布，含 AI 生成的图片或视频", isPresented: $showMediaRejection) {
        Button("返回编辑", role: .cancel) {}
      } message: { Text(mediaRejection) }
  }

  private func endInput() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
  }

  private func editPhoto(_ item: EditorAttachment) {
    guard item.kind == "image", !locked else { return }
    endInput()
    activePhoto = item
  }

  @ViewBuilder private var attachments: some View {
    if !draft.inlineMedia.isEmpty {
      EditorMediaShelf(draft: draft, edit: editPhoto).disabled(locked)
    }
    if draft.availableSlots > 0 {
      toolLayout {
        PhotosPicker(selection: $choice, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
          Label(draft.isArticle ? "正文插入图片或视频" : "添加照片或视频", systemImage: "photo.on.rectangle.angled")
            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.accessibilityIdentifier("pick-post-media")
        if draft.availableSlots > 1 {
          PhotosPicker(selection: $choices, maxSelectionCount: draft.availableSlots, selectionBehavior: .ordered,
                       matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
            Text("多选").font(.subheadline.weight(.medium)).tapTarget()
          }.accessibilityIdentifier("pick-multiple-media")
        }
        if !typeSize.isAccessibilitySize { Spacer() }
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
          Button { Task { await openCamera() } } label: { Image(systemName: "camera") }
            .actionCircle().accessibilityLabel("拍摄照片")
        }
      }.disabled(locked)
    }
    if preparing { ProgressView("读取媒体…") }
    if draft.attachments.isEmpty {
      Text("请分享自己的作品。禁止发布 AI 生成的图片和视频。")
        .font(.footnote).foregroundStyle(.secondary)
    } else {
      Text("仅发布原创图片和视频，公开媒体需通过审核。")
        .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("editor-media-policy")
    }
  }

  private func loadQuote() async {
    let kind = draft.kind, id = draft.id
    quote = nil
    guard !draft.submitted, draft.postID == nil else { return }
    do {
      let result = try await PublishingQuote.fetch(store.api, kind: kind, post: draft.postID, version: draft.version)
      if !Task.isCancelled, library.current(id)?.kind == kind { quote = result }
    } catch {
      if !Task.isCancelled, !completed { self.error = userMessage(error) }
    }
  }
  private func prepareSubmission() async {
    guard !working, !locating, translation == nil else { return }
    endInput()
    guard let current = library.current(draft.id) else { return }
    if current.submitted { await send(); return }
    guard current.articleIssue == nil, current.mediaRestriction(original: quotedOriginal) == nil else { return }
    working = true; error = ""
    do {
      let q = try await PublishingQuote.fetch(store.api, kind: current.kind, post: current.postID, version: current.version)
      guard library.current(current.id)?.requestID == current.requestID else {
        working = false
        error = "草稿内容已变化，请确认后重新提交。"
        return
      }
      quote = q; working = false
      guard q.allowed || current.postID != nil else {
        error = q.exhausted + "草稿已保留。"
        return
      }
      await send()
    } catch { working = false; await handle(error) }
  }
  private func send() async {
    guard !working, let current = library.current(draft.id), current.hasContent else { return }
    guard current.submitted || current.mediaRestriction(original: quotedOriginal) == nil else { return }
    working = true; error = ""
    defer { working = false }
    do {
      var body: [String: Any] = ["requestId": current.requestID,"text": current.text.trimmed,"visibility": current.visibility,
                                 "kind": current.kind]
      if current.postID == nil {
        if let model = current.deviceModel ?? (!current.submitted ? PostingDevice.model : nil) { body["deviceModel"] = model }
        if let city = current.locationCity { body["locationCity"] = city }
      }
      if let version = current.version { body["version"] = version }
      if !current.isRepost {
        body["placement"] = current.wirePlacement; body["layout"] = current.wireLayout
        if current.isArticle {
          body["articleTitle"] = current.articleTitle?.trimmed
          body["articleLead"] = current.articleLead?.trimmed
          body["mediaParagraphs"] = current.mediaParagraphs
        }
        body["attachments"] = try current.orderedMedia.map { item -> [String: String] in
          if let ref = item.remote { return ["id":ref.id] }
          let bytes = try library.data(item, draft: current.id)
          return ["kind":item.kind, "dataBase64":bytes.base64EncodedString()]
        }
      }
      guard library.markAttempt(current.id, pending: true) else { return }
      let saved: Post = try await store.api.call(current.postID.map { "posts/" + $0 } ?? "posts", current.postID == nil ? "POST" : "PATCH", body)
      completed = true
      store.applyPostUpdate(saved)
      await store.refresh(force: true)
      didSave(saved.pendingReview)
    } catch { await handle(error) }
  }
  private func handle(_ issue: Error) async {
    if let service = issue as? ServiceError {
      if service.isGeneratedMediaRejection {
        library.rejectGeneratedMedia(draft.id, index: service.attachmentIndex)
        if draft.isRepost { quotedOriginal = nil }
        mediaRejection = service.message + (library.saveError.isEmpty ? " 草稿已保留。" : " " + library.saveError)
        showMediaRejection = true
        return
      }
      if service.definitivelyRejected { library.markAttempt(draft.id, pending: false) }
      if service.error == "post_conflict" || service.error == "version_conflict", let id = draft.postID {
        conflict = try? await store.api.call("posts/" + id)
      }
      if service.error == "quota_exhausted" { await loadQuote() }
    }
    error = userMessage(issue)
  }
  private func conflictPage(_ latest: Post) -> some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 15) {
          Text("这篇帖子已在其他设备修改。请核对线上内容，再继续处理本机草稿。")
          if latest.originalId != nil {
            if let text = latest.commentary { StickerText(text) }
            RepostCard(post: latest, interactive: false)
          } else {
            PostBodyView.reading(latest, display: latest.readingSource(expanded: true), expanded: true)
          }
          Button("保留我的修改，基于此版本继续") {
            let allowed = Set(latest.displayMedia.map(\.id))
            library.update(draft.id) {
              $0.version = latest.version ?? 1
              $0.attachments.removeAll { item in item.remote.map { !allowed.contains($0.id) } ?? false }
            }
            conflict = nil; error = ""; Task { await loadQuote() }
          }.buttonStyle(.borderedProminent).tint(palette.fill).foregroundStyle(palette.onFill)
          Text("已被线上版本移除的附件会从本草稿中移除。").font(.footnote).foregroundStyle(.secondary)
        }.padding(18)
      }.navigationTitle("最新发布版本").toolbar { Button("关闭") { conflict = nil } }
    }
  }

  private func importItems(_ items: [PhotosPickerItem], asCover: Bool = false) async {
    guard !preparing, !working else { return }
    preparing = true; error = ""; defer { preparing = false }
    let anchor = asCover ? nil : draft.insertionPoint(at: formatting.editor?.sourceSelection.location)
    do {
      for item in items {
        let video = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
        let data: Data?
        if video { data = try await item.loadTransferable(type: LibraryVideo.self)?.data }
        else if let raw = try await item.loadTransferable(type: LibraryPhoto.self)?.data {
          // Keep policy errors distinct from Photos transfer failures.
          data = try await Task.detached(priority: .userInitiated) { try preparedPhoto(raw) }.value
        } else { data = nil }
        try Task.checkCancellation()
        guard let data else { throw Issue(message: "无法读取所选文件。") }
        try library.attach(data, kind: video ? "video" : "image", to: draft.id, asCover: asCover, afterParagraph: anchor)
      }
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
  }
  private func openCamera() async {
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    let granted = status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : status == .authorized
    if granted { camera = true } else { error = "相机权限未开启。可选择已有图片，或在系统设置中允许拍摄。" }
  }
  private func receiveCamera(_ photo: UIImage?) {
    camera = false
    guard let photo else { return }
    preparing = true
    Task {
      defer { preparing = false }
      do {
        let data = try await Task.detached(priority: .userInitiated) {
          guard let bytes = photo.jpegData(compressionQuality: 0.9) else { throw Issue(message: "无法读取拍摄的照片。") }
          return try preparedPhoto(bytes)
        }.value
        try library.attach(data, kind: "image", to: draft.id, afterParagraph: draft.insertionPoint(at: formatting.editor?.sourceSelection.location))
      } catch { self.error = userMessage(error) }
    }
  }
}

private struct EditorPreview: View {
  let draft: EditorDraft
  let original: Post?
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var library: EditorDraftLibrary
  @Environment(\.dismiss) private var dismiss
  @State private var detail = false
  @State private var media: [PostBodyMedia] = []
  @State private var error = ""
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Picker("预览位置", selection: $detail) { Text("首页").tag(false); Text("全文").tag(true) }.pickerStyle(.segmented)
          if let restriction = draft.mediaRestriction(original: original) {
            InlineError(message: restriction)
          } else if !draft.attachments.isEmpty {
            Label("提交时将检查媒体来源。禁止发布 AI 生成的图片和视频。", systemImage: "info.circle")
              .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("preview-media-policy")
          }
          Hairline()
          if detail {
            HStack { Avatar(name: store.me?.name ?? "", avatar: store.me?.avatar, size: 40); Text(store.me?.name ?? "").font(.headline) }
            content
          } else {
            HStack(alignment: .top, spacing: 10) {
              Avatar(name: store.me?.name ?? "", avatar: store.me?.avatar).frame(minWidth: 44, minHeight: 44)
              VStack(alignment: .leading, spacing: 6) {
                Text(store.me?.name ?? "").font(.headline)
                content
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          InlineError(message: error)
        }.padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: 700).frame(maxWidth: .infinity)
      }.navigationTitle("发布预览").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("返回编辑") { dismiss() }.accessibilityIdentifier("preview-done") }
        .task {
          do {
            media = try draft.orderedMedia.map { item in
              if let ref = item.remote { return .remote(ref) }
              return .local(id:item.id,kind:item.kind,data:try library.data(item, draft:draft.id))
            }
          } catch { self.error = userMessage(error) }
        }
    }
  }
  @ViewBuilder private var content: some View {
    PostOriginLine(model: draft.deviceModel ?? (draft.postID == nil ? PostingDevice.model : nil),
                   city: draft.locationCity, date: draft.publishedAt)
    if let original, draft.isRepost {
      if !draft.text.trimmed.isEmpty { StickerText(PostTypography.styled(draft.text, expanded: detail)) }
      RepostCard(post: original, interactive: false)
    } else {
      PostBodyView(text: draft.text.trimmed, media: media, layout: draft.wireLayout, placement: draft.wirePlacement,
                   kind: draft.kind, expanded: detail, articleTitle: draft.isArticle ? draft.articleTitle?.trimmed : nil,
                   articleLead: draft.isArticle ? draft.articleLead?.trimmed : nil,
                   mediaParagraphs: draft.isArticle ? draft.mediaParagraphs : nil, hasArticleCover: draft.cover != nil)
    }
    if draft.visibility == "private" { Label("仅自己可见", systemImage: "lock").font(.caption).foregroundStyle(.secondary) }
  }

}

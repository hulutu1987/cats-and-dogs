import AVFoundation
import PhotosUI
import SwiftUI

struct ArticleHeaderEditor: View {
  let draft: EditorDraft
  @Binding var coverChoice: PhotosPickerItem?
  let edit: (EditorAttachment) -> Void
  @EnvironmentObject private var library: EditorDraftLibrary

  private func field(_ key: WritableKeyPath<EditorDraft, String?>) -> Binding<String> {
    Binding(get: { library.current(draft.id)?[keyPath: key] ?? "" },
            set: { value in
              guard value != (library.current(draft.id)?[keyPath: key] ?? "") else { return }
              library.update(draft.id) { $0[keyPath: key] = value }
            })
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let cover = draft.cover {
        Button { edit(cover) } label: {
          Color.softSurface.aspectRatio(16/9, contentMode: .fit)
            .overlay { EditorThumbnail(item: cover, draftID: draft.id) }
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(alignment: .bottomLeading) {
              Label("编辑封面", systemImage: "crop").font(.caption.weight(.medium))
                .foregroundStyle(.white).padding(8).background(.black.opacity(0.62), in: Capsule()).padding(10)
            }
        }.buttonStyle(.plain).accessibilityLabel("编辑封面").accessibilityIdentifier("edit-cover")
        HStack {
          PhotosPicker(selection: $coverChoice, matching: .images, preferredItemEncoding: .current) {
            Label("更换封面", systemImage: "photo")
          }.accessibilityIdentifier("pick-article-cover")
          Spacer()
          Button(role: .destructive) { library.remove(cover, from: draft.id) } label: {
            Label("移除封面", systemImage: "trash")
          }
        }.font(.subheadline)
      } else {
        PhotosPicker(selection: $coverChoice, matching: .images, preferredItemEncoding: .current) {
          VStack(spacing: 8) {
            Image(systemName: "photo.badge.plus").font(.title2)
            Text("添加封面").font(.headline)
            Text("16:9").font(.caption.monospacedDigit()).foregroundStyle(Color.mutedInk)
          }.frame(maxWidth: .infinity).frame(height: 124)
            .background(Color.accentWash, in: RoundedRectangle(cornerRadius: 16))
        }.accessibilityIdentifier("pick-article-cover").disabled(draft.attachments.count >= 9)
      }
      TextField("标题", text: field(\.articleTitle), axis: .vertical)
        .font(.title2.bold()).lineLimit(1...3).accessibilityIdentifier("article-title-field")
      EditableLinks(text: field(\.articleTitle))
      counter(draft.articleTitle, limit: 80)
      Hairline()
      TextField("前文 · 写一段吸引读者的简介", text: field(\.articleLead), axis: .vertical)
        .font(.body).lineLimit(2...6).accessibilityIdentifier("article-lead-field")
      EditableLinks(text: field(\.articleLead))
      counter(draft.articleLead, limit: 240)
      Hairline()
    }
  }
  @ViewBuilder private func counter(_ value: String?, limit: Int) -> some View {
    let count = value?.trimmed.unicodeScalars.count ?? 0
    if count > limit - 16 {
      Text("\(count)/\(limit)").font(.caption.monospacedDigit())
        .foregroundStyle(count > limit ? Color.coral : .mutedInk).frame(maxWidth: .infinity, alignment: .trailing)
    }
  }
}

struct EditorMediaShelf: View {
  @Environment(\.interestPalette) private var palette
  let draft: EditorDraft
  let edit: (EditorAttachment) -> Void
  @EnvironmentObject private var library: EditorDraftLibrary
  @State private var moveTarget: String?
  @State private var positionItem: EditorAttachment?
  @State private var dragToken = UUID().uuidString
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let items = draft.inlineMedia
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(draft.isArticle ? "正文插图与视频" : "图片与视频").font(.subheadline.weight(.semibold))
        Spacer()
        Text("\(items.count)/\(draft.isArticle ? 8 : 9)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      if draft.isArticle {
        ForEach(items) { item in
          HStack(spacing: 14) {
            tile(item, items).frame(width: 104, height: 88).clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
              Text(item.kind == "video" ? "视频" : "图片").font(.subheadline.weight(.medium))
              Button { positionItem = item } label: {
                Label(placement(item), systemImage: "text.insert").lineLimit(2).frame(minHeight: 44)
              }.font(.subheadline).accessibilityIdentifier("place-media-" + item.id)
            }
            Spacer(minLength: 0)
            if item.kind == "image" && !item.isGenerated {
              Menu {
                Button("设为封面", systemImage: "photo.artframe") {
                  library.update(draft.id) { $0.useAsCover(item.id) }
                }
              } label: { Image(systemName: "ellipsis").tapTarget() }
                .accessibilityLabel("图片选项")
            }
          }
        }
      } else {
        layoutControls
        PostMediaGrid(items: items, layout: draft.shortLayout) { item in tile(item, items) }
        Picker("媒体位置", selection: Binding(get: { draft.placement }, set: { placement in
          library.update(draft.id) { $0.placement = placement }
        })) {
          Text("正文上方").tag("before")
          Text("正文下方").tag("after")
        }.pickerStyle(.segmented).accessibilityIdentifier("media-placement")
      }
      if items.count > 1 {
        Text("长按拖动调整顺序").font(.caption).foregroundStyle(.secondary)
      }
    }
    .sheet(item: $positionItem) { item in
      ParagraphPicker(paragraphs: draft.paragraphs, selected: item.afterParagraph) { point in
        library.update(draft.id) { $0.place(item.id, after: point) }
      }
    }
  }

  private func placement(_ item: EditorAttachment) -> String {
    guard let point = item.afterParagraph else { return "正文末尾" }
    return point == 0 ? "正文开头" : "第 \(min(point, draft.paragraphs.count)) 段后"
  }

  private var layoutControls: some View {
    let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: typeSize >= .xxLarge ? 2 : 4)
    return LazyVGrid(columns: columns, spacing: 6) {
      ForEach(["grid4", "grid6", "grid9", "horizontal"], id: \.self) { option in
        let selected = draft.shortLayout == option
        let label = option == "horizontal" ? "横排" : "\(option.suffix(1)) 格"
        Button {
          library.update(draft.id) { $0.layout = option }
        } label: {
          VStack(spacing: 4) {
            LayoutGlyph(layout: option).frame(width: 22, height: 15)
            Text(label).font(.caption.weight(.medium))
          }.frame(maxWidth: .infinity, minHeight: 55)
            .background(selected ? palette.wash : Color.softSurface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { if selected { RoundedRectangle(cornerRadius: 12).stroke(palette.ink, lineWidth: 1.5) } }
        }.buttonStyle(.plain)
          .foregroundStyle(selected ? palette.ink : .mutedInk)
          .accessibilityLabel(label).accessibilityIdentifier("editor-option-" + option)
          .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }

  private func move(_ id: String, to target: String) {
    guard id != target, draft.inlineMedia.contains(where: { $0.id == id }) else { return }
    withAnimation(.snappy) { library.update(draft.id) { $0.moveMedia(id, to: target) } }
  }

  private func tile(_ item: EditorAttachment, _ items: [EditorAttachment]) -> some View {
    let i = items.firstIndex(where: { $0.id == item.id }) ?? 0
    let image = item.kind == "image"
    return ZStack {
      if image {
        Button { edit(item) } label: {
          EditorThumbnail(item: item, draftID: draft.id).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("编辑第 \(i + 1) 张图片")
          .accessibilityIdentifier("edit-image-\(i)")
      } else {
        EditorThumbnail(item: item, draftID: draft.id)
          .accessibilityElement(children: .ignore).accessibilityLabel("视频 \(i+1)")
      }
    }
    .overlay(alignment: .topLeading) {
      Text("\(i+1)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.white)
        .frame(width: 21, height: 21).background(.black.opacity(0.6), in: Circle()).padding(6).allowsHitTesting(false)
    }
    .overlay(alignment: .topTrailing) {
      Button { library.remove(item, from: draft.id) } label: {
        Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(.white)
          .frame(width: 24, height: 24).background(.black.opacity(0.62), in: Circle())
          .padding(5).frame(width: 44, height: 44, alignment: .topTrailing).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("移除第 \(i + 1) 个附件")
    }
    .overlay(alignment: .bottomLeading) {
      if item.isGenerated {
        Text("请移除").font(.caption.bold()).foregroundStyle(.white).padding(5).background(.red, in: Capsule())
          .padding(4).accessibilityIdentifier("generated-attachment-\(i)")
      }
    }
    .overlay {
      if moveTarget == item.id { RoundedRectangle(cornerRadius: 9).strokeBorder(palette.ink, lineWidth: 4) }
    }
    .contentShape(Rectangle())
    .draggable(dragToken + "/" + item.id)
    .dropDestination(for: String.self) { payload, _ in
      let prefix = dragToken + "/"
      guard let data = payload.first, data.hasPrefix(prefix) else { return false }
      move(String(data.dropFirst(prefix.count)), to: item.id)
      return true
    } isTargeted: { value in
      if value { moveTarget = item.id } else if moveTarget == item.id { moveTarget = nil }
    }
    .accessibilityActions {
      if i > 0 { Button("前移") { move(item.id, to: items[i - 1].id) } }
      if i + 1 < items.count { Button("后移") { move(item.id, to: items[i + 1].id) } }
    }
  }
}

private struct LayoutGlyph: Shape {
  let layout: String
  func path(in rect: CGRect) -> Path {
    let columns = layout == "grid4" ? 2 : 3
    let rows = layout == "horizontal" ? 1 : (layout == "grid9" ? 3 : 2)
    let w = (rect.width + 1.5) / CGFloat(columns)
    let h = (rect.height + 1.5) / CGFloat(rows)
    var path = Path()
    for y in 0..<rows {
      for x in 0..<columns {
        path.addRoundedRect(in: CGRect(x: CGFloat(x) * w, y: CGFloat(y) * h, width: w-1.5, height: h-1.5),
                            cornerSize: CGSize(width: 1, height: 1))
      }
    }
    return path
  }
}

private struct ParagraphPicker: View {
  let paragraphs: [String]
  let selected: Int?
  let choose: (Int?) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        row("正文开头", 0)
        row("正文末尾", nil)
        ForEach(paragraphs.indices, id: \.self) { i in
          row("第 \(i + 1) 段后", i + 1, preview: paragraphs[i])
        }
      }.navigationTitle("插入位置").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }.presentationDetents([.medium, .large])
  }
  private func row(_ name: String, _ index: Int?, preview: String? = nil) -> some View {
    Button {
      choose(index); dismiss()
    } label: {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(name).foregroundStyle(Color.ink)
          if let preview { Text(preview).lineLimit(1).font(.subheadline).foregroundStyle(.secondary) }
        }
        Spacer()
        if selected == index { Image(systemName: "checkmark") }
      }
    }.accessibilityIdentifier("paragraph-" + (index.map(String.init) ?? "end"))
  }
}

private struct EditorThumbnail: View {
  let item: EditorAttachment
  let draftID: String
  @EnvironmentObject private var library: EditorDraftLibrary
  @EnvironmentObject private var store: Store
  @State private var thumbnail: UIImage?
  @State private var failed = false
  var body: some View {
    GeometryReader { box in
      ZStack {
        Color.softSurface
        if let thumbnail {
          Image(uiImage: thumbnail).resizable().scaledToFill()
            .frame(width: box.size.width, height: box.size.height).clipped()
        } else if failed { Image(systemName: "photo.badge.exclamationmark") }
        else if item.kind != "video" { ProgressView() }
        if item.kind == "video" {
          Image(systemName: "play.fill").foregroundStyle(.white).padding(9).background(.black.opacity(0.5), in: Circle())
        }
      }.frame(width: box.size.width, height: box.size.height).clipped()
    }
    .task(id: item.id) {
      thumbnail = nil; failed = false
      do {
        let loaded: UIImage
        if let remote = item.remote {
          guard let path = remote.thumbnailPath ?? (remote.kind == "image" ? remote.path : nil) else { return }
          loaded = try await store.image(path)
        } else {
          let data = try library.data(item, draft: draftID)
          if item.kind == "video" {
            let path = try LocalMedia.temporary(data, suffix: "mp4")
            defer { try? FileManager.default.removeItem(at: path) }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: path))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 600, height: 600)
            loaded = UIImage(cgImage: try await generator.image(at: .zero).image)
          } else {
            loaded = try await Task.detached(priority: .utility) { try decodeImage(data, maximum: 1024) }.value
          }
        }
        try Task.checkCancellation()
        thumbnail = loaded
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

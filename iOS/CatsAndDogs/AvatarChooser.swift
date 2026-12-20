import AVFoundation
import PhotosUI
import SwiftUI

struct EditableAvatar: View {
  let name: String
  let value: String
  let size: CGFloat

  var body: some View {
    Avatar(name: name.trimmed, avatar: value, size: size)
      .overlay(alignment: .bottomTrailing) {
        Image(systemName: "camera.fill")
          .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 24, height: 24)
          .background(Color.actionFill, in: Circle())
          .overlay { Circle().strokeBorder(Color.timelineSurface, lineWidth: 2) }
          .offset(x: 3, y: 3)
      }
      .accessibilityHidden(true)
  }
}

struct OwnAvatarSheet: View {
  let profile: Person
  @EnvironmentObject private var store: Store

  var body: some View {
    AvatarChooser(name: profile.name, value: profile.avatar ?? "", button: "保存") { updated in
      try await store.saveProfile(["avatar": updated], owner: profile.id)
    }
  }
}

private struct AvatarPhoto: Identifiable {
  let id = UUID()
  let source: CGImage
  var frame: CGImage
  var crop = AvatarCrop()

  init(_ image: CGImage) {
    source = image
    frame = image
  }
  var size: CGSize { CGSize(width: frame.width, height: frame.height) }
}

struct AvatarChooser: View {
  @Environment(\.interestPalette) private var palette
  let name: String
  let button: String
  let apply: @MainActor (String) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var store: Store
  @State private var initial: String
  @State private var selected: String
  @State private var kind: PetKind
  @State private var pickerItem: PhotosPickerItem?
  @State private var editedPhoto: AvatarPhoto?
  @State private var editing: AvatarPhoto?
  @State private var busy = false
  @State private var error = ""

  init(name: String, value: String, button: String = "完成",
       apply: @escaping @MainActor (String) async throws -> Void) {
    self.name = name
    self.button = button
    self.apply = apply
    _initial = State(initialValue: value)
    _selected = State(initialValue: value)
    _kind = State(initialValue: AvatarImages.dogs.contains(value) ? .dog : .cat)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 19) {
          Avatar(name: name.trimmed, avatar: selected, size: 108)
            .dynamicTypeSize(...DynamicTypeSize.large)
            .accessibilityHidden(false).accessibilityLabel(AvatarImages.label(selected))
            .accessibilityIdentifier("avatar-preview")
          Picker("系统头像", selection: $kind) {
            ForEach(PetKind.allCases, id: \.self) { Text($0.name).tag($0) }
          }.pickerStyle(.segmented)
          presets
          PhotosPicker(selection: $pickerItem, matching: .images, preferredItemEncoding: .current) {
            Label("从相册选择", systemImage: "photo.on.rectangle")
              .frame(maxWidth: .infinity).font(.headline)
          }.actionCapsule(prominent: true).accessibilityIdentifier("avatar-album")
          #if CATS_DOGS_PUBLIC
          Text("仅上传裁剪后的头像。内测成员可见，测试库保留历史版本。")
            .font(.footnote).foregroundStyle(Color.mutedInk).multilineTextAlignment(.center)
          #endif
          if selected.hasPrefix(AvatarImages.prefix) {
            Button("重新裁剪", systemImage: "crop") {
              if let editedPhoto { editing = editedPhoto }
              else if let bitmap = AvatarImages.photo(selected)?.cgImage { editing = AvatarPhoto(bitmap) }
              else { error = "无法打开原头像，请从相册重新选择。" }
            }.tapTarget().accessibilityIdentifier("avatar-recrop")
          }
          if !selected.isEmpty {
            Button("恢复默认头像") { choose("") }.foregroundStyle(Color.mutedInk)
              .tapTarget().accessibilityIdentifier("avatar-reset")
          }
        }
        .disabled(busy)
        .padding(20).frame(maxWidth: 480).frame(maxWidth: .infinity)
      }
      .background(Color.paper)
      .navigationTitle("选择头像").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(busy).accessibilityIdentifier("avatar-cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
          if busy { ProgressView() }
          else {
            Button(button) { Task { await commit() } }
              .disabled(selected == initial).accessibilityIdentifier("avatar-confirm")
          }
        }
      }
      .alert("无法更新头像", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
        Button("知道了", role: .cancel) {}
      } message: { Text(error) }
      .task(id: selected) {
        if store.me != nil { store.api.prepareForPublishing() }
      }
      .task(id: pickerItem) {
        guard let item = pickerItem else { return }
        busy = true
        defer { busy = false; pickerItem = nil }
        do {
          guard let raw = try await item.loadTransferable(type: Data.self) else {
            throw Issue(message: "读取照片失败，请选择其他图片。")
          }
          try Task.checkCancellation()
          let image = try await Task.detached(priority: .userInitiated) { try AvatarImages.open(raw) }.value
          try Task.checkCancellation()
          editing = AvatarPhoto(image)
        } catch { if !Task.isCancelled { self.error = userMessage(error) } }
      }
      .fullScreenCover(item: $editing) { photo in
        AvatarCropEditor(photo: photo) { updated, encoded in
          editedPhoto = updated
          selected = encoded
        }
      }
    }
    .interactiveDismissDisabled(busy)
  }

  private var presets: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
      ForEach(kind == .cat ? AvatarImages.cats : AvatarImages.dogs, id: \.self) { key in
        let active = key == selected
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button { choose(key) } label: {
          Image("avatar_" + key).resizable().scaledToFit()
            .clipShape(shape)
            .overlay { if active { shape.strokeBorder(palette.fill, lineWidth: 3) } }
            .overlay(alignment: .bottomTrailing) {
              if active {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18, weight: .bold))
                  .symbolRenderingMode(.palette).foregroundStyle(palette.onFill, palette.fill)
                  .background(.white, in: Circle()).offset(x: 3, y: 3)
              }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .accessibilityLabel(AvatarImages.label(key))
          .accessibilityAddTraits(active ? .isSelected : [])
          .accessibilityIdentifier("avatar-" + key)
      }
    }
  }

  private func choose(_ value: String) {
    selected = value
    editedPhoto = nil
  }

  private func commit() async {
    guard !busy, selected != initial else { return }
    busy = true
    defer { busy = false }
    do {
      try await apply(selected)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}

private struct AvatarCropEditor: View {
  @State var photo: AvatarPhoto
  let apply: (AvatarPhoto, String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.verticalSizeClass) private var height
  @State private var busy = false
  @State private var error = ""
  @State private var dragStart: CGPoint?
  @State private var pinchStart: CGFloat?

  var body: some View {
    NavigationStack {
      Group {
        if height == .compact {
          HStack { canvas; controls.frame(maxWidth: 225) }
        } else {
          VStack { canvas; controls.frame(maxWidth: 500) }
        }
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
      .background(Color.black.ignoresSafeArea())
      .disabled(busy)
      .navigationTitle("裁剪头像").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(busy).accessibilityIdentifier("crop-avatar-cancel")
        }
        ToolbarItem(placement: .confirmationAction) {
          if busy { ProgressView() }
          else { Button("应用", action: save).accessibilityIdentifier("crop-avatar-apply") }
        }
      }
      .alert("无法裁剪", isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
        Button("知道了", role: .cancel) {}
      } message: { Text(error) }
    }.environment(\.colorScheme, .dark)
  }

  private var controls: some View {
    VStack(spacing: 12) {
      Text("拖动选框，双指缩放").font(.footnote).foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      HStack {
        Image(systemName: "minus.magnifyingglass")
        Slider(value: Binding(get: { photo.crop.zoom }, set: zoom), in: 1...4).tint(.white)
          .accessibilityLabel("头像缩放").accessibilityIdentifier("avatar-zoom")
        Image(systemName: "plus.magnifyingglass")
      }
      HStack {
        Button("旋转", systemImage: "rotate.right", action: rotate)
          .tapTarget().accessibilityIdentifier("avatar-rotate")
        Spacer()
        Button("重置", systemImage: "arrow.counterclockwise") {
          photo.frame = photo.source
          photo.crop = AvatarCrop()
        }.disabled(photo.crop == AvatarCrop()).tapTarget().accessibilityIdentifier("avatar-crop-reset")
      }.buttonStyle(.borderless).tint(.white)
    }
  }

  private var canvas: some View {
    GeometryReader { box in
      let fit = AVMakeRect(aspectRatio: photo.size, insideRect: CGRect(origin: .zero, size: box.size))
      let area = photo.crop.square(in: fit)
      let radius = area.width * 0.18
      ZStack {
        Image(decorative: photo.frame, scale: 1).resizable()
          .frame(width: fit.width, height: fit.height).position(x: fit.midX, y: fit.midY)
        Path { path in
          path.addRect(fit)
          path.addRoundedRect(in: area, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }.fill(.black.opacity(0.63), style: FillStyle(eoFill: true))
        RoundedRectangle(cornerRadius: radius, style: .continuous)
          .strokeBorder(.white, lineWidth: 2)
          .frame(width: area.width, height: area.height).position(x: area.midX, y: area.midY)
        if dragStart != nil || pinchStart != nil {
          Path { path in
            for part in [CGFloat(1) / 3, CGFloat(2) / 3] {
              let x = area.minX + part * area.width, y = area.minY + part * area.height
              path.move(to: CGPoint(x: x, y: area.minY)); path.addLine(to: CGPoint(x: x, y: area.maxY))
              path.move(to: CGPoint(x: area.minX, y: y)); path.addLine(to: CGPoint(x: area.maxX, y: y))
            }
          }.stroke(.white.opacity(0.45), lineWidth: 0.75)
        }
      }
      .frame(width: box.size.width, height: box.size.height)
      .contentShape(Rectangle())
      .gesture(drag(fit: fit, area: area))
      .simultaneousGesture(MagnifyGesture()
        .onChanged { value in
          if pinchStart == nil { pinchStart = photo.crop.zoom }
          zoom((pinchStart ?? 1) * value.magnification)
        }
        .onEnded { _ in pinchStart = nil })
      .accessibilityElement(children: .ignore).accessibilityLabel("头像裁剪框")
      .accessibilityIdentifier("avatar-frame")
      .accessibilityAction(named: "左移") { shift(-0.05, 0) }
      .accessibilityAction(named: "右移") { shift(0.05, 0) }
      .accessibilityAction(named: "上移") { shift(0, -0.05) }
      .accessibilityAction(named: "下移") { shift(0, 0.05) }
    }
  }

  private func shift(_ x: CGFloat, _ y: CGFloat) {
    photo.crop.center.x += x
    photo.crop.center.y += y
    photo.crop.constrain(to: photo.size)
  }

  private func zoom(_ amount: CGFloat) {
    photo.crop.zoom = amount
    photo.crop.constrain(to: photo.size)
  }

  private func drag(fit: CGRect, area: CGRect) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        guard fit.width > 0, fit.height > 0, fit.contains(value.startLocation) else { return }
        if dragStart == nil {
          dragStart = area.contains(value.startLocation) ? photo.crop.center :
            CGPoint(x: (value.startLocation.x - fit.minX) / fit.width, y: (value.startLocation.y - fit.minY) / fit.height)
        }
        guard let start = dragStart else { return }
        photo.crop.center = CGPoint(x: start.x + value.translation.width / fit.width,
                                    y: start.y + value.translation.height / fit.height)
        photo.crop.constrain(to: photo.size)
      }
      .onEnded { _ in dragStart = nil }
  }

  private func rotate() {
    guard !busy else { return }
    var next = photo.crop
    next.rotate()
    let source = photo.source, target = next
    busy = true
    Task {
      defer { busy = false }
      do {
        photo.frame = try await Task.detached(priority: .userInitiated) { try target.oriented(source) }.value
        photo.crop = target
      } catch { self.error = userMessage(error) }
    }
  }

  private func save() {
    guard !busy else { return }
    busy = true
    let current = photo
    Task {
      defer { busy = false }
      do {
        let encoded = try await Task.detached(priority: .userInitiated) { try current.crop.export(current.frame) }.value
        apply(current, encoded)
        dismiss()
      } catch { self.error = userMessage(error) }
    }
  }
}

import SwiftUI
import AVFoundation

struct DraftPhotoEditor: View {
  let draftID: String
  let item: EditorAttachment
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var library: EditorDraftLibrary
  @State private var original: CGImage?
  @State private var frame: CGImage?
  @State private var edit = PhotoAdjustment()
  @State private var working = false
  @State private var error = ""
  @State private var preset = "原图"

  var body: some View {
    NavigationStack {
      VStack(spacing: 14) {
        if let frame {
          CropCanvas(bitmap: frame, edit: $edit, preset: $preset)
            .padding(.horizontal, 20).padding(.vertical, 12)
          controls(frame)
        } else if error.isEmpty { Spacer(); ProgressView("正在载入原图"); Spacer() }
        if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.footnote).padding() }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black.ignoresSafeArea())
      .toolbarColorScheme(.dark, for: .navigationBar)
      .navigationTitle("编辑图片").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(working).accessibilityIdentifier("cancel-photo")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("应用") { apply() }
            .disabled(working || frame == nil).accessibilityIdentifier("apply-photo")
        }
      }
      .task {
        do {
          guard !item.isGenerated, item.kind == "image" else { throw Issue(message: "此附件无法编辑。") }
          let data: Data
          if let ref = item.remote { data = try await store.api.bytes(path: ref.path) }
          else { data = try library.data(item, draft: draftID) }
          let source = try await Task.detached(priority: .userInitiated) { try PhotoAdjustment.open(data) }.value
          try Task.checkCancellation()
          original = source; frame = source
        } catch { if !Task.isCancelled { self.error = userMessage(error) } }
      }
    }
    .interactiveDismissDisabled(working).environment(\.colorScheme, .dark)
  }

  private func controls(_ bitmap: CGImage) -> some View {
    VStack(spacing: 14) {
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(["原图", "自由", "1:1", "4:3", "16:9", "9:16"], id: \.self) { name in
            Button {
              preset = name
              let parts = name.split(separator: ":").compactMap { Double($0) }
              if name != "自由" {
                edit.fit(parts.count == 2 ? CGFloat(parts[0] / parts[1]) : nil,
                         image: CGSize(width: bitmap.width, height: bitmap.height))
              }
            } label: {
              Text(name).font(.subheadline.weight(.medium)).padding(.horizontal, 13).frame(minHeight: 40)
                .foregroundStyle(preset == name ? .black : .white)
                .background(preset == name ? .white : Color.white.opacity(0.12), in: Capsule())
            }.accessibilityIdentifier("crop-" + name)
          }
        }
      }.scrollIndicators(.hidden)
      HStack {
        Image(systemName: "sun.min")
        Slider(value: $edit.brightness, in: -0.4...0.4).tint(.white).accessibilityLabel("亮度")
        Image(systemName: "sun.max.fill")
      }.padding(.horizontal, 6)
      HStack(spacing: 16) {
        Button { edit.rotate(); preset = "自由"; reorient() } label: { Label("旋转", systemImage: "rotate.right") }
          .accessibilityIdentifier("rotate-photo")
        Spacer()
        Button { edit.mirror(); reorient() } label: { Label("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") }
          .accessibilityIdentifier("mirror-photo")
        Spacer()
        Button { edit = PhotoAdjustment(); frame = original; preset = "原图"; error = "" } label: {
          Label("还原", systemImage: "arrow.counterclockwise")
        }.disabled(edit == PhotoAdjustment()).accessibilityIdentifier("reset-photo")
      }.buttonStyle(.borderless).tint(.white).frame(minHeight: 44)
    }.padding(.horizontal, 18).padding(.bottom, 12).disabled(working)
  }

  private func reorient() {
    guard let original else { return }
    working = true
    Task {
      defer { working = false }
      let value = edit
      do { frame = try await Task.detached(priority: .userInitiated) { try value.render(original, preview: true) }.value }
      catch { self.error = userMessage(error) }
    }
  }
  private func apply() {
    guard let original, !working else { return }
    guard edit != PhotoAdjustment() else { dismiss(); return }
    working = true
    Task {
      defer { working = false }
      let value = edit
      do {
        let data = try await Task.detached(priority: .userInitiated) { try value.export(original) }.value
        try library.applyPhoto(data, replacing: item, in: draftID)
        dismiss()
      } catch { self.error = userMessage(error) }
    }
  }
}

private struct CropCanvas: View {
  let bitmap: CGImage
  @Binding var edit: PhotoAdjustment
  @Binding var preset: String
  @State private var start: CGRect?

  var body: some View {
    GeometryReader { box in
      let fitted = AVMakeRect(aspectRatio: CGSize(width: bitmap.width, height: bitmap.height),
                              insideRect: CGRect(origin: .zero, size: box.size))
      let c = edit.crop
      let rect = CGRect(x: fitted.minX + c.minX * fitted.width, y: fitted.minY + c.minY * fitted.height,
                        width: c.width * fitted.width, height: c.height * fitted.height)
      ZStack {
        Image(decorative: bitmap, scale: 1).resizable().brightness(edit.brightness)
          .frame(width: fitted.width, height: fitted.height).position(x: fitted.midX, y: fitted.midY)
        Path { path in path.addRect(fitted); path.addRect(rect) }
          .fill(.black.opacity(0.64), style: FillStyle(eoFill: true)).allowsHitTesting(false)
        Path { path in
          for i in 1...2 {
            let x = rect.minX + rect.width * CGFloat(i) / 3
            let y = rect.minY + rect.height * CGFloat(i) / 3
            path.move(to: CGPoint(x: x, y: rect.minY)); path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: y)); path.addLine(to: CGPoint(x: rect.maxX, y: y))
          }
        }.stroke(.white.opacity(0.4), lineWidth: 0.6)
        Rectangle().stroke(.white, lineWidth: 1.3).frame(width: rect.width, height: rect.height)
          .contentShape(Rectangle()).gesture(drag(nil, fitted.size))
          .position(x: rect.midX, y: rect.midY)
        ForEach(0..<4, id: \.self) { corner in
          Circle().fill(.white).frame(width: 13, height: 13).shadow(radius: 2)
            .frame(width: 44, height: 44).contentShape(Rectangle()).gesture(drag(corner, fitted.size))
            .position(x: corner.isMultiple(of: 2) ? rect.minX : rect.maxX,
                      y: corner < 2 ? rect.minY : rect.maxY)
        }
      }
    }.accessibilityElement(children: .ignore).accessibilityLabel("裁剪区域")
      .accessibilityHint("拖动四角裁剪，拖动中间移动选框")
  }

  private func drag(_ corner: Int?, _ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { value in
        guard size.width > 0, size.height > 0 else { return }
        let r = start ?? edit.crop
        start = r
        let dx = value.translation.width / size.width, dy = value.translation.height / size.height
        if let corner {
          preset = "自由"
          let minW = min(0.25, 50 / size.width), minH = min(0.25, 50 / size.height)
          let x1 = corner.isMultiple(of: 2) ? max(0, min(r.maxX - minW, r.minX + dx)) : r.minX
          let x2 = corner.isMultiple(of: 2) ? r.maxX : min(1, max(r.minX + minW, r.maxX + dx))
          let y1 = corner < 2 ? max(0, min(r.maxY - minH, r.minY + dy)) : r.minY
          let y2 = corner < 2 ? r.maxY : min(1, max(r.minY + minH, r.maxY + dy))
          edit.crop = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
        } else {
          edit.crop.origin.x = min(1 - r.width, max(0, r.minX + dx))
          edit.crop.origin.y = min(1 - r.height, max(0, r.minY + dy))
        }
      }
      .onEnded { _ in start = nil }
  }
}

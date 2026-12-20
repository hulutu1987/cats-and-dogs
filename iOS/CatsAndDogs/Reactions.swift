import SwiftUI

// Signed reaction values are retained on the wire. Both choices express appreciation.
enum PetKind: Int, CaseIterable {
  case cat = 1
  case dog = -1

  var name: String { self == .cat ? "猫猫" : "狗狗" }
  var reaction: String { name + "赞" }
  var trait: String { self == .cat ? "安静观察" : "热情交流" }
  var ink: Color {
    self == .cat
      ? .adaptive(0x7452C7, 0xC3ACFF, highLight: 0x503293, highDark: 0xE1D7FF)
      : .adaptive(0x695503, 0xFFE262, highLight: 0x473701, highDark: 0xFFF8AD)
  }
  var wash: Color {
    self == .cat ? .adaptive(0xF1EBFF, 0x30264B) : .adaptive(0xFFF3A8, 0x403501)
  }
  var fill: Color { self == .cat ? ink : .adaptive(0xFFDC18, 0xFFDF3B) }
  var identifier: String { self == .cat ? "like-" : "dislike-" }
}

// The same 24-unit drawing is used in the feed, comment rows, profile and inbox.
struct PetFace: View {
  var kind: PetKind
  var filled = false
  var size: CGFloat = 23

  var body: some View {
    Canvas { context, bounds in
      context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
      let accent = GraphicsContext.Shading.color(kind.ink)
      let detail = GraphicsContext.Shading.color(filled ? (kind == .dog ? Color.adaptive(0x241D05, 0x241D05) : .timelineSurface) : kind.ink)
      let stroke = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
      let cat = kind == .cat
      var face = Path()
      if cat {
        face.move(to: .init(x: 3.1, y: 11))
        face.addLine(to: .init(x: 3, y: 4.3))
        face.addQuadCurve(to: .init(x: 4.7, y: 3.4), control: .init(x: 3, y: 2.2))
        face.addLine(to: .init(x: 8.7, y: 6.2))
        face.addQuadCurve(to: .init(x: 15.3, y: 6.2), control: .init(x: 12, y: 5.2))
        face.addLine(to: .init(x: 19.3, y: 3.4))
        face.addQuadCurve(to: .init(x: 21, y: 4.3), control: .init(x: 21, y: 2.2))
        face.addLine(to: .init(x: 20.9, y: 11))
        face.addCurve(to: .init(x: 12, y: 21), control1: .init(x: 23, y: 17), control2: .init(x: 18, y: 21))
        face.addCurve(to: .init(x: 3.1, y: 11), control1: .init(x: 6, y: 21), control2: .init(x: 1, y: 17))
      } else {
        face.move(to: .init(x: 7.4, y: 5.5))
        face.addQuadCurve(to: .init(x: 16.6, y: 5.5), control: .init(x: 12, y: 3.6))
        face.addCurve(to: .init(x: 20.2, y: 14.6), control1: .init(x: 18.9, y: 6), control2: .init(x: 19.5, y: 10))
        face.addCurve(to: .init(x: 12, y: 21), control1: .init(x: 21, y: 18.8), control2: .init(x: 16.7, y: 21))
        face.addCurve(to: .init(x: 3.8, y: 14.6), control1: .init(x: 7.3, y: 21), control2: .init(x: 3, y: 18.8))
        face.addCurve(to: .init(x: 7.4, y: 5.5), control1: .init(x: 4.5, y: 10), control2: .init(x: 5.1, y: 6))
      }
      face.closeSubpath()
      if filled { context.fill(face, with: .color(kind.fill)) }
      context.stroke(face, with: accent, style: stroke)
      for side in [1.0, -1.0] {
        var half = context
        half.translateBy(x: 12, y: 0)
        half.scaleBy(x: side, y: 1)
        if cat {
          var whisker = Path()
          whisker.move(to: .init(x: 7, y: 14))
          whisker.addLine(to: .init(x: 11, y: 13))
          whisker.move(to: .init(x: 7, y: 16.3))
          whisker.addLine(to: .init(x: 10.7, y: 17.4))
          half.stroke(whisker, with: accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        } else {
          var ear = Path()
          ear.move(to: .init(x: 4.5, y: 5.5))
          ear.addCurve(to: .init(x: 11, y: 12.4), control1: .init(x: 8.7, y: 2.4), control2: .init(x: 10.9, y: 8.9))
          ear.addCurve(to: .init(x: 6.7, y: 13.4), control1: .init(x: 11.4, y: 16), control2: .init(x: 8.2, y: 15.6))
          ear.addQuadCurve(to: .init(x: 4.5, y: 5.5), control: .init(x: 6.1, y: 8.4))
          half.fill(ear, with: accent)
          half.stroke(ear, with: accent, style: StrokeStyle(lineWidth: 1.25))
          if filled {
            var seam = Path()
            seam.move(to: .init(x: 4.7, y: 6.1))
            seam.addQuadCurve(to: .init(x: 7.6, y: 14.9), control: .init(x: 6.2, y: 9))
            half.stroke(seam, with: detail, style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
          }
        }
        half.fill(Path(ellipseIn: .init(x: 2.5, y: 10.7, width: 2.1, height: 2.7)), with: detail)
        var smile = Path()
        smile.move(to: .init(x: 0, y: 15.3))
        smile.addQuadCurve(to: .init(x: 2.5, y: 16.4), control: .init(x: 0.6, y: 17.7))
        half.stroke(smile, with: detail, style: StrokeStyle(lineWidth: 1.45, lineCap: .round))
      }
      let nose: CGRect = cat ? CGRect(x: 10.9, y: 13.4, width: 2.2, height: 1.9)
                              : CGRect(x: 10, y: 13.2, width: 4, height: 2.6)
      context.fill(Path(ellipseIn: nose), with: detail)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

struct ReactionSymbol: View {
  let kind: PetKind
  let selected: Bool
  var count: Int = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("petReactionAnimations") private var animations = true
  @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 23
  @State private var pulse = 0

  var body: some View {
    let cat = kind == .cat
    let staticIcon = reduceMotion || !animations
    PetFace(kind: kind, filled: selected, size: min(side, 30))
      .keyframeAnimator(initialValue: 0.0, trigger: pulse) { face, time in
        let t = staticIcon ? 0.0 : time
        let wave = sin(t * .pi)
        face
          .scaleEffect(1 + wave * (cat ? 0.17 : 0.09))
          .rotationEffect(.degrees((cat ? -8 : 13) * sin(4 * .pi * t) * wave))
          .offset(y: cat ? 0 : -7 * abs(sin(2 * .pi * t)) * (1 - t))
          .overlay {
            if t > 0 && t < 1 {
              ForEach(0..<3, id: \.self) { i in
                let direction = Double(i - 1)
                Image(systemName: cat ? "sparkle" : "pawprint.fill")
                  .font(.system(size: i == 1 ? 11 : 8, weight: .bold))
                  .foregroundStyle(kind.ink)
                  .rotationEffect(.degrees(cat ? 75 * t : direction * 24))
                  .offset(x: direction * (9 + 11 * t), y: -8 - (i == 1 ? 25 : 14) * t)
                  .opacity(wave)
              }
              .allowsHitTesting(false)
            }
          }
      } keyframes: { _ in
        MoveKeyframe(0.0)
        LinearKeyframe(1.0, duration: 0.57)
      }
      .onChange(of: [count, selected ? 1 : 0]) { old, new in
        if !staticIcon && (new[0] > old[0] || new[1] > old[1]) { pulse &+= 1 }
      }
      .accessibilityHidden(true)
  }
}

struct SentimentGlyph: View {
  let kind: PetKind
  let selected: Bool
  let count: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("petReactionAnimations") private var animations = true
  var body: some View {
    HStack(spacing: 3) {
      ReactionSymbol(kind: kind, selected: selected, count: count)
      Text(count.formatted(.number.notation(.compactName)))
        .font(.caption.weight(count > 0 ? .semibold : .regular)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.7)
        .contentTransition(.numericText(value: Double(count)))
        .animation(reduceMotion || !animations ? nil : .snappy(duration: 0.22), value: count)
    }
    .foregroundStyle(kind.ink)
    .padding(.horizontal, 4).padding(.vertical, 3)
    .background { if count > 0 { Capsule().fill(kind.wash) } }
    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .contentShape(Rectangle()).accessibilityHidden(true)
  }
}

extension View {
  func petAction(_ pet: PetKind, selected: Bool, count: Int, id: String, comment: Bool = false) -> some View {
    accessibilityLabel(Text(pet.reaction))
      .accessibilityValue(Text(String(count)))
      .accessibilityHint(selected ? "再次轻点取消" : pet.trait + "，两种赞可互换")
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityIdentifier((comment ? "comment-" : "") + pet.identifier + id)
      .help(pet.reaction)
  }
}

struct OriginLabel: View {
  let marker: String?
  var body: some View {
    if marker == "ai_generated" {
      Label("含 AI 生成内容，无法转发", systemImage: "info.circle.fill")
        .font(.caption.weight(.medium)).foregroundStyle(Color.mutedInk)
        .accessibilityHint("文件的来源记录声明含有 AI 生成内容。")
    }
  }
}

import SwiftUI

/// A private projection of the signed-in account. No client-side camp assignment.
struct PetAffinity: Decodable {
  let cat, dog, samples: Int
  let camp: String

  var title: String {
    switch camp {
    case "cat": "猫系 · 安静观察"
    case "dog": "狗系 · 热情交流"
    case "balanced": "猫狗均衡"
    default: "探索中"
    }
  }
  var percentages: String { "猫系 \(cat)%，狗系 \(dog)%" }
  var valid: Bool {
    (0...100).contains(cat) && (0...100).contains(dog) && cat + dog == 100 && samples >= 0
      && ["cat", "dog", "balanced", "exploring"].contains(camp)
      && (samples != 0 || cat == 50) && ((samples < 3) == (camp == "exploring"))
  }
}

struct PetAffinityCard: View {
  let affinity: PetAffinity?
  let loadFailed: Bool
  @State private var showRules = false
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var current: PetAffinity? { affinity?.valid == true ? affinity : nil }

  var body: some View {
    Button { showRules = true } label: {
      VStack(alignment: .leading, spacing: 13) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text("猫狗兴趣值").font(.headline)
          Image(systemName: "info.circle").font(.subheadline).foregroundStyle(Color.mutedInk)
          Spacer(minLength: 3)
          if !type.isAccessibilitySize {
            Text("近 30 天").font(.caption).foregroundStyle(Color.mutedInk)
          }
        }
        if let value = current {
          let columns = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 4))
          columns {
            metric(.cat, value.cat)
            if !type.isAccessibilitySize { Spacer(minLength: 3) }
            metric(.dog, value.dog)
          }
          PetRatioBar(cat: value.cat)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: value.cat)
          let summary = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 4))
          summary {
            Text(value.title).font(.subheadline.weight(.semibold))
            if !type.isAccessibilitySize { Spacer(minLength: 3) }
            Label("仅自己可见", systemImage: "lock.fill")
              .font(.caption).foregroundStyle(Color.mutedInk)
          }
          if value.samples < 3 {
            Text(value.samples == 0 ? "从各 50% 出发，阅读、发帖或互动后会自动变化。" : "再积累 \(3 - value.samples) 次有效行为，就能看到你的倾向。")
              .font(.footnote).foregroundStyle(Color.mutedInk)
          }
        } else {
          HStack(spacing: 8) {
            PetFace(kind: .cat)
            PetFace(kind: .dog)
            Text("暂时无法获取兴趣值，请下拉刷新。").font(.footnote)
          }
        }
        if loadFailed && current != nil {
          Text("更新失败，显示上次结果。下拉可重试。").font(.caption)
        }
      }
      .foregroundStyle(Color.ink)
      .padding(16)
      .background(LinearGradient(colors: [PetKind.cat.wash, Color.timelineSurface, PetKind.dog.wash],
                                 startPoint: .topLeading, endPoint: .bottomTrailing),
                  in: RoundedRectangle(cornerRadius: 22, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.timelineLine, lineWidth: 0.7)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("猫狗兴趣值")
    .accessibilityValue(current.map { "\($0.percentages)，\($0.title)，近 30 天，仅自己可见" } ?? "暂时无法获取")
    .accessibilityHint("查看系统如何自动判断兴趣倾向")
    .accessibilityIdentifier("pet-affinity")
    .sheet(isPresented: $showRules) { PetRules(affinity: current) }
  }

  private func metric(_ kind: PetKind, _ number: Int) -> some View {
    HStack(spacing: 7) {
      PetFace(kind: kind, filled: true, size: 33)
      VStack(alignment: .leading, spacing: 0) {
        Text(kind == .cat ? "猫系" : "狗系").font(.caption.weight(.medium))
        Text("\(number)%").font(.system(.title2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
      }
    }.foregroundStyle(kind.ink)
  }
}

private struct PetRatioBar: View {
  let cat: Int
  var body: some View {
    GeometryReader { size in
      let gap: CGFloat = cat == 0 || cat == 100 ? 0 : 3
      let width = max(0, size.size.width - gap)
      HStack(spacing: gap) {
        if cat > 0 { Capsule().fill(PetKind.cat.ink).frame(width: width * CGFloat(cat) / 100) }
        if cat < 100 { Capsule().fill(PetKind.dog.fill) }
      }
    }.frame(height: 7).accessibilityHidden(true)
  }
}

private struct PetRules: View {
  let affinity: PetAffinity?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          VStack(alignment: .leading, spacing: 7) {
            Text("我的兴趣倾向").font(.title2.bold()).accessibilityIdentifier("pet-affinity-rules")
            if let affinity {
              Text("近 30 天 · \(affinity.samples) 次有效行为").font(.subheadline)
                .foregroundStyle(Color.mutedInk)
            }
            Text("系统根据你在社区的活动自动判断阵营，只有你能看到。它会随着你的习惯改变。")
          }
          trait(.cat, "阅读他人的公开帖、发布原创，或给帖子和评论送猫猫赞。")
          trait(.dog, "转发他人的作品、在他人帖子下评论或回复，或给帖子和评论送狗狗赞。")
          VStack(alignment: .leading, spacing: 9) {
            Text("两种赞，都表示喜欢").font(.headline)
            Text("任何阵营都能送两种赞。每条内容只能保留一个，点另一种切换，再点一次取消。只有你送出的赞影响你的兴趣值。")
          }
          VStack(alignment: .leading, spacing: 9) {
            Text("怎样计算？").font(.headline)
            Text("每次有效行为计 1 次。按最近 30 个 UTC 日期统计，同一原帖的阅读和评论每天各计一次，转发只计一次。赞只算当前选择。给自己点赞、私密或不可见的内容不计入。")
            Text("不足 3 次时显示探索中。之后，猫系或狗系超过 55% 即显示相应阵营，其余为猫狗均衡。不会影响公开综合分或发帖权限。")
          }.font(.subheadline).foregroundStyle(Color.mutedInk)
        }.padding(20).frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
      }.background(Color.timelineSurface)
      .navigationTitle("猫狗兴趣值").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
      }
    }
  }

  private func trait(_ kind: PetKind, _ detail: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      PetFace(kind: kind, filled: true, size: 34)
      VStack(alignment: .leading, spacing: 6) {
        Text((kind == .cat ? "猫系 · " : "狗系 · ") + kind.trait)
          .font(.headline).foregroundStyle(kind.ink)
        Text(detail).font(.subheadline)
      }
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(kind.wash, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }
}

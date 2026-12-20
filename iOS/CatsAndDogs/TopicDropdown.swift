import SwiftUI

struct TopicDropdown: View {
  let topics: SearchTopics
  let query: String
  let choose: (Trend) -> Void
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    if SearchTopics.terms(query).isEmpty {
      if !topics.personal.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          section("猜你想搜", symbol: "sparkle.magnifyingglass", color: .accentInk)
          ScrollView(.horizontal) {
            HStack(spacing: 8) {
              ForEach(topics.personal.prefix(3), id: \.topic) { item in
                Button { choose(item) } label: {
                  HStack(spacing: 6) {
                    Text("#").fontWeight(.bold).foregroundStyle(Color.accentInk)
                    Text(verbatim: item.topic).lineLimit(1).truncationMode(.tail)
                      .frame(maxWidth: size.isAccessibilitySize ? 270 : 170)
                    HStack(spacing: 3) {
                      Image(systemName: "flame.fill").font(.caption2).foregroundStyle(Color.coral)
                      heat(item)
                    }
                  }
                  .font(.subheadline.weight(.medium)).foregroundStyle(Color.ink)
                  .padding(.horizontal, 12).padding(.vertical, 9)
                  .background(Color.softSurface, in: Capsule())
                  .frame(minHeight: 44).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.topic)
                .accessibilityValue("热度 " + item.score.formatted())
                .accessibilityIdentifier("suggested-topic-" + item.topic)
              }
            }.padding(.horizontal)
          }.scrollIndicators(.hidden)
          section("热门搜索", symbol: "flame.fill", color: .coral)
          ForEach(Array(topics.hot.prefix(5).enumerated()), id: \.element.topic) { index, item in
            topicRow(item, rank: index + 1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("topic-dropdown")
      }
    } else {
      let matched = topics.matches(query)
      if !matched.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          section("相关话题", symbol: "number", color: .accentInk)
          ForEach(matched, id: \.topic) { topicRow($0, rank: nil) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Hairline()
      }
    }
  }

  private func section(_ title: String, symbol: String, color: Color) -> some View {
    HStack(spacing: 6) {
      Image(systemName: symbol).font(.subheadline.weight(.semibold))
        .foregroundStyle(color).accessibilityHidden(true)
      Text(title).font(.headline).foregroundStyle(Color.ink)
    }
    .accessibilityAddTraits(.isHeader)
    .padding(.horizontal).padding(.top, 14).padding(.bottom, 7)
  }

  private func heat(_ item: Trend) -> some View {
    Text(item.score.formatted(.number.precision(.fractionLength(0...1))))
      .font(.caption.monospacedDigit()).foregroundStyle(Color.mutedInk)
  }

  private func topicRow(_ item: Trend, rank: Int?) -> some View {
    Button { choose(item) } label: {
      HStack(spacing: 12) {
        if let rank {
          Text(String(rank)).font(.body.weight(.bold)).monospacedDigit()
            .foregroundStyle(rank < 4 ? Color.coral : Color.mutedInk).frame(minWidth: 20)
        } else {
          Image(systemName: "number").font(.subheadline).foregroundStyle(Color.accentInk).frame(width: 20)
        }
        let contents = size.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
          : AnyLayout(HStackLayout(spacing: 10))
        contents {
          Text(verbatim: item.topic).font(.body.weight(.medium)).foregroundStyle(Color.ink)
            .multilineTextAlignment(.leading).lineLimit(size.isAccessibilitySize ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 4) {
            Text("热度").font(.caption).foregroundStyle(Color.mutedInk)
            heat(item)
          }.fixedSize()
        }
        Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Color.mutedInk)
      }.padding(.horizontal).padding(.vertical, 9).frame(minHeight: 48).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel((rank.map { "第 \($0) 名，" } ?? "") + item.topic)
    .accessibilityValue("热度 " + item.score.formatted())
    .accessibilityHint("在首页查看话题")
    .accessibilityIdentifier((rank == nil ? "related-topic-" : "hot-topic-") + item.topic)
  }
}

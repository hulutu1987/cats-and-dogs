import SwiftUI

/// The same spacing and media order are used in the draft, preview and published post.
/// A second group is still reachable when the author changes a nine-image post to four-up.
struct PostMediaGrid<Item: Identifiable, Cell: View>: View {
  let items: [Item]
  let layout: String
  var cellSize: CGFloat = 112
  @ViewBuilder let cell: (Item) -> Cell

  private var capacity: Int {
    switch layout {
    case "grid6": 6
    case "grid9": 9
    default: 4
    }
  }

  @ViewBuilder var body: some View {
    if layout == "horizontal" {
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          ForEach(items) { item in
            cell(item)
              .frame(width: cellSize, height: cellSize)
              .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
              .contentShape(Rectangle())
          }
        }.scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      .scrollTargetBehavior(.viewAligned)
      .accessibilityIdentifier("post-horizontal-media")
    } else {
      let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 3), count: capacity == 4 ? 2 : 3)
      let starts = Array(stride(from: 0, to: items.count, by: capacity))
      VStack(spacing: 8) {
        ForEach(starts, id: \.self) { start in
          LazyVGrid(columns: columns, alignment: .leading, spacing: 3) {
            ForEach(items[start..<min(start + capacity, items.count)]) { item in
              Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay { cell(item) }
                .clipped()
                .contentShape(Rectangle())
            }
          }
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
      }
      .accessibilityIdentifier("post-grid-\(capacity)")
    }
  }
}

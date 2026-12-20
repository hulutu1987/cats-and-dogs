import SwiftUI

private struct ReadGeometry: Equatable {
  var viewport = CGRect.null
  var posts: [String: CGRect] = [:]
}
private enum ReadGeometryKey: PreferenceKey {
  static let defaultValue = ReadGeometry()
  static func reduce(value: inout ReadGeometry, nextValue: () -> ReadGeometry) {
    let next = nextValue()
    if !next.viewport.isNull { value.viewport = next.viewport }
    value.posts.merge(next.posts, uniquingKeysWith: { _, newer in newer })
  }
}

extension View {
  @ViewBuilder func measuredForReading(post: Post, reader: String?) -> some View {
    if reader != nil && reader != post.authorId && post.visibility == "public" {
      background {
        GeometryReader { proxy in
          Color.clear.preference(
            key: ReadGeometryKey.self,
            value: ReadGeometry(posts: [post.id: proxy.frame(in: .global)]))
        }
      }
    } else {
      self
    }
  }
  func monitorReading(active: Bool) -> some View { modifier(ReadViewport(active: active)) }
}

@MainActor private final class ReadTimers: ObservableObject {
  private var pending: [String: Task<Void, Never>] = [:]
  func update(_ visible: Set<String>, store: Store) {
    for id in Set(pending.keys).subtracting(visible) { pending.removeValue(forKey: id)?.cancel() }
    for id in visible where pending[id] == nil {
      pending[id] = Task {
        do { try await Task.sleep(for: .seconds(2)) } catch { return }
        guard UIApplication.shared.applicationState == .active else { return }
        await store.recordRead(post: id)
      }
    }
  }
}

private struct ReadViewport: ViewModifier {
  let active: Bool
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @StateObject private var timers = ReadTimers()
  @State private var visible = Set<String>()
  @State private var onScreen = false
  private var enabled: Bool {
    onScreen && active && phase == .active && !store.rechecking && store.authorizationError.isEmpty
      && store.timelineReport == nil && store.repostPrompt == nil
  }
  func body(content: Content) -> some View {
    content.background {
      GeometryReader { proxy in
        // The ScrollView is already laid out inside the navigation and tab bars.
        // Its global frame and the measured cards share the same coordinates.
        let viewport = proxy.frame(in: .global)
        Color.clear.preference(key: ReadGeometryKey.self, value: ReadGeometry(viewport: viewport))
      }
    }.onPreferenceChange(ReadGeometryKey.self) { geometry in
      let viewport = geometry.viewport
      let ids = Set(
        geometry.posts.compactMap { id, frame -> String? in
          guard !viewport.isNull, frame.width > 0, frame.height > 0 else { return nil }
          let intersection = frame.intersection(viewport)
          guard !intersection.isNull else { return nil }
          let readableArea = min(frame.width, viewport.width) * min(frame.height, viewport.height)
          return intersection.width * intersection.height >= readableArea / 2
            ? id : nil
        })
      if visible != ids { visible = ids }
    }.onChange(of: visible) { _, new in timers.update(enabled ? new : [], store: store) }
      .onChange(of: enabled) { _, new in timers.update(new ? visible : [], store: store) }
      .onAppear {
        onScreen = true
        timers.update(enabled ? visible : [], store: store)
      }
      .onDisappear {
        onScreen = false
        timers.update([], store: store)
      }
  }
}

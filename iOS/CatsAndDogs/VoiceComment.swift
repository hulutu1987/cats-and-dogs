import AVFAudio
import SwiftUI

enum VoiceTiming {
  static func seconds(_ duration: Double?) -> Int? {
    guard let duration, duration.isFinite, duration > 0,
          let rounded = Int(exactly: duration.rounded()) else { return nil }
    return max(1, rounded)
  }

  static func measure(_ data: Data) -> Int? {
    // Inspect the container without starting playback or activating the audio session.
    seconds(try? AVAudioPlayer(data: data).duration)
  }

  static func width(_ seconds: Int?) -> CGFloat {
    min(236, 112 + 2 * CGFloat(seconds ?? 0))
  }
}

/// Public comments can contain only an authorized audio path. Keep only the
/// measured seconds in this session. Playback still checks current access.
@MainActor final class VoiceDurationCache {
  private let known = NSCache<NSString, NSNumber>()
  private var pending = [String: Task<Int?, Never>]()
  private var generation = UUID()

  init() { known.countLimit = 256 }

  func clear() {
    generation = UUID()
    pending.values.forEach { $0.cancel() }
    pending.removeAll()
    known.removeAllObjects()
  }

  func remember(_ seconds: Int, path: String) {
    known.setObject(NSNumber(value: seconds), forKey: path as NSString)
  }

  func read(_ path: String, fetch: @escaping @MainActor () async throws -> Data) async -> Int? {
    let ticket = generation
    while ticket == generation && !Task.isCancelled {
      if let value = known.object(forKey: path as NSString) { return value.intValue }
      if let current = pending[path] { return await current.value }
      if pending.count >= 2, let active = pending.values.first {
        _ = await active.value
        continue
      }
      let task = Task<Int?, Never> {
        defer { if self.generation == ticket { self.pending[path] = nil } }
        guard !Task.isCancelled, let data = try? await fetch(), !Task.isCancelled else { return nil }
        let seconds = await Task.detached(priority: .utility) { VoiceTiming.measure(data) }.value
        guard let seconds, !Task.isCancelled, self.generation == ticket else { return nil }
        self.remember(seconds, path: path)
        return seconds
      }
      pending[path] = task
      return await task.value
    }
    return nil
  }
}

struct CommentContent: View {
  let comment: Comment
  @State private var expanded = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if comment.hasVoice, let path = comment.audioPath {
      VStack(alignment: .leading, spacing: 0) {
        VoicePlayback(path: path, seconds: comment.audioDuration).id(path)
        if !comment.text.trimmed.isEmpty {
          Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
          } label: {
            HStack(spacing: 5) {
              Text(expanded ? "收起文字" : "展开文字")
                .font(.subheadline.weight(.medium)).contentTransition(.identity)
              Image(systemName: "chevron.down").font(.caption2.bold())
                .rotationEffect(.degrees(expanded ? 180 : 0)).accessibilityHidden(true)
            }
            .foregroundStyle(Color.accentInk)
            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityIdentifier("voice-transcript-" + comment.id)
          if expanded {
            bodyText
              .padding(.horizontal, 12).padding(.vertical, 10)
              .background(Color.softSurface, in: RoundedRectangle(cornerRadius: 12))
              .transition(.opacity)
          }
        }
      }
    } else if !comment.text.isEmpty {
      bodyText
    }
  }

  private var bodyText: some View {
    LocalizedPostContent(original: comment.text) {
      StickerText($0).textSelection(.enabled)
    }
  }
}

private struct VoiceTail: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.midY - 1))
    path.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: rect.midY + 1),
                      control: CGPoint(x: rect.minX - 0.5, y: rect.midY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    path.closeSubpath()
    return path
  }
}

private struct VoiceWaves: View {
  let animated: Bool
  @State private var count = 1

  var body: some View {
    Canvas { context, size in
      let origin = CGPoint(x: 2, y: size.height / 2)
      let ink = GraphicsContext.Shading.foreground
      context.fill(Path(ellipseIn: CGRect(x: origin.x - 2, y: origin.y - 2, width: 4, height: 4)), with: ink)
      for index in 1...(animated ? count : 3) {
        var arc = Path()
        arc.addArc(center: origin, radius: CGFloat(index * 5 + 1),
                   startAngle: .degrees(-38), endAngle: .degrees(38), clockwise: false)
        context.stroke(arc, with: ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
      }
    }
    .frame(width: 24, height: 24)
    .task(id: animated) {
      count = 1
      guard animated else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(230)) } catch { return }
        count = count % 3 + 1
      }
    }
  }
}

struct VoiceBar: View {
  let seconds: Int?
  let playing: Bool
  let loading: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .subheadline) private var minimumWidth: CGFloat = 108

  var body: some View {
    HStack(spacing: 6) {
      Group {
        if loading {
          ProgressView().controlSize(.small).tint(Color.accentInk)
        } else if playing && reduceMotion {
          Image(systemName: "stop.fill").font(.body)
        } else {
          VoiceWaves(animated: playing)
        }
      }.frame(width: 24, height: 24)
      Spacer(minLength: 0)
      Text(verbatim: seconds.map { "\($0)″" } ?? "…")
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.65)
    }
    .padding(.leading, 13).padding(.trailing, 14).padding(.vertical, 5)
    .frame(minHeight: 40)
    .foregroundStyle(Color.accentInk)
    .background {
      let fill = Color.accentWash.overlay(Color.accentInk.opacity(playing ? 0.13 : 0))
      fill.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(alignment: .leading) {
          fill.frame(width: 8, height: 14).clipShape(VoiceTail()).offset(x: -6)
        }
    }
    .padding(.leading, 6)
    .frame(maxWidth: max(VoiceTiming.width(seconds), minimumWidth), minHeight: 44)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel((loading ? "取消载入语音" : playing ? "停止播放" : "播放语音")
      + (seconds.map { "，\($0) 秒" } ?? ""))
  }
}

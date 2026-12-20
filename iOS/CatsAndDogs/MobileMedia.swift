import AVFoundation
import AVKit
import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum LocalMedia {
  static let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    "catsdogs-playback", isDirectory: true)
  static func clearPreviousPlayback() {
    try? FileManager.default.removeItem(at: directory)
  }
  static func newFile(suffix: String) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
  }
  static func temporary(_ data: Data, suffix: String) throws -> URL {
    let file = try newFile(suffix: suffix)
    try data.write(to: file, options: [.atomic, .completeFileProtection])
    return file
  }
}
struct LibraryPhoto: Transferable {
  let data: Data
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size > 0, size <= 64 * 1024 * 1024 else {
        throw Issue(message: "原图过大，请选择 64 MiB 以内的图片。")
      }
      let raw = try Data(contentsOf: received.file, options: .mappedIfSafe)
      return Self(data: raw)
    }
  }
}
struct LibraryVideo: Transferable {
  let data: Data
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .movie) { received in
      let size = try received.file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size > 0, size <= 24 * 1024 * 1024 else { throw Issue(message: "请选择 24 MiB 以内的视频。") }
      let asset = AVURLAsset(url: received.file)
      let seconds = try await asset.load(.duration).seconds
      guard seconds.isFinite, seconds > 0, seconds <= 60,
        let track = try await asset.loadTracks(withMediaType: .video).first
      else {
        throw Issue(message: "请选择不超过 60 秒的 MP4 或 MOV 视频。")
      }
      let dimensions = try await track.load(.naturalSize)
      let descriptions = try await track.load(.formatDescriptions)
      guard let format = descriptions.first,
        [kCMVideoCodecType_H264, kCMVideoCodecType_HEVC].contains(
          CMFormatDescriptionGetMediaSubType(format)),
        max(abs(dimensions.width), abs(dimensions.height)) <= 4096,
        min(abs(dimensions.width), abs(dimensions.height)) <= 2160
      else {
        throw Issue(message: "请选择最高 4K 的 H.264 或 HEVC 视频。")
      }
      let raw = try Data(contentsOf: received.file)
      guard raw.count >= 12, raw[4..<8] == Data("ftyp".utf8) else {
        throw Issue(message: "支持 MP4 和 MOV 视频。")
      }
      return Self(data: raw)
    }
  }
}
struct VideoPoster: View {
  let path: String?
  var body: some View {
    ZStack {
      if let path {
        MediaView(path: path, canRetry: false, timeline: true).allowsHitTesting(false)
      } else {
        RoundedRectangle(cornerRadius: 13).fill(Color.softSurface).aspectRatio(
          1.78, contentMode: .fit)
      }
      Image(systemName: "play.fill").foregroundStyle(.white).padding(13).background(
        .black.opacity(0.65), in: Circle())
    }.accessibilityElement(children: .ignore).accessibilityLabel("视频")
  }
}
extension Notification.Name { static let communityPlaybackBegan = Self("catsdogsMediaPlaybackBegan") }
private struct PostMoviePlayer: UIViewControllerRepresentable {
  let player: AVPlayer
  func makeUIViewController(context: Context) -> AVPlayerViewController {
    let controller = AVPlayerViewController()
    controller.allowsVideoFrameAnalysis = false
    controller.player = player
    return controller
  }
  func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
    if controller.player !== player { controller.player = player }
  }
}

struct ClipPlayer: View {
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  let attachment: PostAttachment
  let post: Post?
  @Binding var requested: Bool
  @State private var player: AVPlayer?
  @State private var file: URL?
  @State private var aspect: CGFloat = 16 / 9
  @State private var activeRequest: UUID?
  @State private var owner = UUID()
  @State private var error = ""
  private var downloadablePost: Post? {
    guard let post, MediaCredit(post)?.choices(for: attachment.kind, viewer: store.me?.id) == [.video]
    else { return nil }
    return post
  }
  var body: some View {
    VStack(alignment: .leading) {
      if let player {
        PostMoviePlayer(player: player).aspectRatio(aspect, contentMode: .fit).frame(maxHeight: 520)
          .clipShape(RoundedRectangle(cornerRadius: 14))
          .overlay(alignment: .topTrailing) {
            Button {
              requested = false
              stop()
            } label: {
              Image(systemName: "xmark").font(.body.weight(.semibold))
            }
            .actionCircle().tint(.primary).padding(8)
            .accessibilityLabel("收起视频").accessibilityIdentifier("video-player")
          }
      } else {
        Button {
          requested = true
        } label: {
          VideoPoster(path: attachment.thumbnailPath).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("播放视频").accessibilityIdentifier("play-video")
        .disabled(activeRequest != nil).overlay {
          if activeRequest != nil { ProgressView().tint(.white) }
        }
      }
      if let post = downloadablePost {
        DownloadAction(post: post, attachment: attachment) { save in
          Button("下载视频", systemImage: "arrow.down.to.line", action: save)
            .font(.subheadline.weight(.medium)).buttonStyle(.bordered).buttonBorderShape(.capsule)
            .tapTarget().accessibilityIdentifier("download-video")
        }
      }
      InlineError(message: error)
    }.task(id: requested) { if requested, player == nil { await start() } }
      .onDisappear { stop() }
      .onChange(of: phase) { _, p in
        if p != .active { player?.pause() }
        if p == .background {
          requested = false
          stop()
        }
      }
      .onReceive(
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
      ) {
        // An owner may still be approving Photos access or saving a short clip when playback ends.
        if let item = $0.object as? AVPlayerItem, item === player?.currentItem, downloadablePost == nil {
          requested = false
          stop()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .communityPlaybackBegan)) {
        if $0.object as? UUID != owner {
          requested = false
          stop()
        }
      }
  }
  private func start() async {
    stop()
    error = ""
    let request = UUID()
    activeRequest = request
    do {
      let bytes = try await store.api.bytes(path: attachment.path)
      guard activeRequest == request, phase != .background else { return }
      let quickTime = bytes.count >= 12 && bytes[8..<12] == Data("qt  ".utf8)
      let url = try LocalMedia.temporary(bytes, suffix: quickTime ? "mov" : "mp4")
      file = url
      let asset = AVURLAsset(url: url)
      if let track = try await asset.loadTracks(withMediaType: .video).first {
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let display = size.applying(transform)
        if abs(display.height) > 0 { aspect = abs(display.width / display.height) }
      }
      guard activeRequest == request, phase != .background else { return }
      let av = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      NotificationCenter.default.post(name: .communityPlaybackBegan, object: owner)
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
      player = av
      if phase == .active { av.play() }
    } catch {
      if activeRequest == request {
        self.error = userMessage(error)
        requested = false
        stop()
      }
    }
    if activeRequest == request { activeRequest = nil }
  }
  private func stop() {
    activeRequest = nil
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    if let file { try? FileManager.default.removeItem(at: file) }
    file = nil
  }
}
@MainActor private final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published var playing = false
  @Published var loading = false
  @Published var error = ""
  @Published var actualSeconds: Int?
  private var player: AVAudioPlayer?
  private var generation = UUID()
  let owner = UUID()
  func toggle(path: String?, data: Data?, service: Service) async {
    if playing || loading {
      stop()
      return
    }
    let ticket = UUID()
    generation = ticket
    NotificationCenter.default.post(name: .communityPlaybackBegan, object: owner)
    loading = true
    error = ""
    do {
      let audio: Data
      if let data {
        audio = data
      } else if let path {
        audio = try await service.bytes(path: path)
      } else {
        stop()
        return
      }
      guard generation == ticket else { return }
      let next = try AVAudioPlayer(data: audio)
      actualSeconds = VoiceTiming.seconds(next.duration)
      if let path, let actualSeconds { service.voiceDurations.remember(actualSeconds, path: path) }
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
      next.delegate = self
      player = next
      guard next.prepareToPlay(), next.play() else { throw Issue(message: "暂时无法播放语音。") }
      playing = true
    } catch {
      guard generation == ticket else { return }
      stop()
      self.error = userMessage(error)
    }
    if generation == ticket { loading = false }
  }
  func stop() {
    generation = UUID()
    player?.delegate = nil
    player?.stop()
    player = nil
    playing = false
    loading = false
  }
  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    finished(player, failed: !flag)
  }
  nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    finished(player, failed: true)
  }
  private nonisolated func finished(_ player: AVAudioPlayer, failed: Bool) {
    Task { @MainActor [weak self] in
      guard let self, self.player === player else { return }
      self.stop()
      if failed { self.error = "暂时无法播放语音。" }
    }
  }
}

struct VoicePlayback: View {
  var path: String?
  var seconds: Double?
  var data: Data?
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @StateObject private var engine = AudioPlayback()
  @State private var visible = false
  @State private var measured: Int?
  private var duration: Int? { engine.actualSeconds ?? VoiceTiming.seconds(seconds) ?? measured }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let path {
        Button(action: toggle) {
          VoiceBar(seconds: duration, playing: engine.playing, loading: engine.loading)
        }
        .buttonStyle(.plain).accessibilityIdentifier("play-voice")
        .onGeometryChange(for: Bool.self) { proxy in
          guard let viewport = proxy.bounds(of: .scrollView) else { return true }
          return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { visible = $0 }
        .task(id: visible && phase == .active && duration == nil && !engine.loading) {
          guard visible, phase == .active, duration == nil, !engine.loading else { return }
          // Skip off-screen comments passed during a fast scroll.
          do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
          let api = store.api
          let value = await api.voiceDurations.read(path) { try await api.bytes(path: path) }
          if !Task.isCancelled { measured = value }
        }
      } else {
        // The draft preview shares a compact row with capture status and removal.
        Button(action: toggle) {
          HStack {
            Image(systemName: engine.playing ? "stop.fill" : "play.fill")
            Image(systemName: "waveform").accessibilityHidden(true)
            Text(engine.loading ? "载入语音" : (engine.playing ? "停止播放" : "播放语音"))
              .font(.subheadline.weight(.medium))
          }
        }.buttonStyle(.bordered).buttonBorderShape(.capsule)
          .controlSize(.regular).accessibilityIdentifier("play-voice")
      }
      InlineError(message: engine.error)
    }
    .onDisappear { engine.stop() }
    .onChange(of: phase) { _, p in if p != .active { engine.stop() } }
    .onChange(of: store.changeCount) { _, _ in engine.stop() }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
      if ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
        engine.stop()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .communityPlaybackBegan)) {
      if $0.object as? UUID != engine.owner { engine.stop() }
    }
  }

  private func toggle() {
    Task { await engine.toggle(path: path, data: data, service: store.api) }
  }
}

/// Draft previews use the locally selected original and never contact the media service.
struct DraftClipPreview: View {
  let data: Data
  @Environment(\.scenePhase) private var phase
  @State private var localURL: URL?
  @State private var thumbnail: UIImage?
  @State private var player: AVPlayer?
  @State private var problem = ""
  var body: some View {
    ZStack {
      if let player {
        VideoPlayer(player: player)
      } else if let thumbnail {
        Button {
          guard let localURL else { return }
          let next = AVPlayer(url: localURL)
          do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            player = next
            next.play()
          } catch { problem = userMessage(error) }
        } label: {
          Image(uiImage: thumbnail).resizable().scaledToFit()
            .overlay {
              Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white)
                .shadow(radius: 3)
            }
        }.buttonStyle(.plain).accessibilityLabel("预览已选择的视频")
      } else if !problem.isEmpty {
        Label(problem, systemImage: "film")
      } else {
        ProgressView("正在读取视频预览…")
      }
    }.aspectRatio(thumbnail.map { $0.size.width / max(1, $0.size.height) } ?? 16 / 9, contentMode: .fit)
      .frame(maxHeight: 340).background(Color.softSurface)
      .clipShape(RoundedRectangle(cornerRadius: 13))
      .task(id: data) {
        clear()
        problem = ""
        do {
          let source = data
          let url = try await Task.detached(priority: .utility) {
            let mov = source.count >= 12 && source[8..<12] == Data("qt  ".utf8)
            return try LocalMedia.temporary(source, suffix: mov ? "mov" : "mp4")
          }.value
          if Task.isCancelled {
            try? FileManager.default.removeItem(at: url)
            return
          }
          localURL = url
          let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
          generator.maximumSize = CGSize(width: 800, height: 800)
          generator.appliesPreferredTrackTransform = true
          let result = try await generator.image(at: .zero)
          try Task.checkCancellation()
          thumbnail = UIImage(cgImage: result.image)
        } catch { if !Task.isCancelled { problem = "无法读取视频预览。" } }
      }.onDisappear { clear() }.onChange(of: phase) { _, p in
        if p != .active {
          player?.pause()
          player = nil
        }
      }
  }
  private func clear() {
    player?.pause()
    player?.replaceCurrentItem(with: nil)
    player = nil
    thumbnail = nil
    if let localURL { try? FileManager.default.removeItem(at: localURL) }
    localURL = nil
  }
}

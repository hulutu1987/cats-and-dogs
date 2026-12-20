import AVFAudio
import OSLog
import Speech
import SwiftUI
import UniformTypeIdentifiers

@MainActor private final class LocalSpeech: ObservableObject {
  private var task: SFSpeechRecognitionTask?
  private var activeRequest = UUID()
  private var pending: CheckedContinuation<String?, Never>?
  private var timeout: Task<Void, Never>?
  func recognize(_ file: URL) async -> String? {
    let ticket = UUID()
    activeRequest = ticket
    guard let recognizer = SFSpeechRecognizer(locale: .current), recognizer.isAvailable,
      recognizer.supportsOnDeviceRecognition
    else { return nil }
    let permission = await withCheckedContinuation { c in
      SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
    }
    guard permission == .authorized, !Task.isCancelled, activeRequest == ticket else { return nil }
    let request = SFSpeechURLRecognitionRequest(url: file)
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    return await withTaskCancellationHandler {
      await withCheckedContinuation { c in
        pending = c
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
          let final = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
          guard final != nil || error != nil else { return }
          Task { @MainActor in if self?.activeRequest == ticket { self?.finish(final) } }
        }
        let seconds = (try? AVAudioPlayer(contentsOf:file).duration) ?? 60
        timeout = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(max(15, min(90, seconds * 1.5 + 8)))) } catch { return }
          if self?.activeRequest == ticket { self?.finish(nil) }
        }
      }
    } onCancel: {
      Task { @MainActor in if self.activeRequest == ticket { self.finish(nil) } }
    }
  }
  func finish(_ text: String?) {
    activeRequest = UUID()
    guard let pending else { return }
    self.pending = nil
    timeout?.cancel()
    timeout = nil
    task?.cancel()
    task = nil
    pending.resume(returning: text)
  }
}

@MainActor final class VoiceCapture: ObservableObject {
  @Published var recording = false
  @Published private(set) var started = Date()
  @Published var preparing = false
  @Published var transcribing = false
  @Published var note = ""
  private var recorder: AVAudioRecorder?
  private var recordingURL: URL?
  private var sessionActive = false
  #if DEBUG
  private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "catsdogs", category: "VoiceCapture")
  #endif
  private var deadline: Task<Void, Never>?
  private var recognition: Task<Void, Never>?
  private var generation = UUID()
  private let speech = LocalSpeech()
  func begin(finishAtLimit: @escaping () -> Void) async {
    guard !preparing, !recording else { return }
    cancel()
    let ticket = UUID()
    generation = ticket
    preparing = true
    note = ""
    let allowed = await AVAudioApplication.requestRecordPermission()
    guard ticket == generation else { return }
    preparing = false
    guard allowed else {
      note = "需要麦克风权限才能录制语音。"
      return
    }
    do {
      NotificationCenter.default.post(name: .communityPlaybackBegan, object: UUID())
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
      try session.setActive(true)
      sessionActive = true
      #if DEBUG
      Self.log.notice("begin inputAvailable=\(session.isInputAvailable) routedInput=\(!session.currentRoute.inputs.isEmpty)")
      #endif
      guard session.isInputAvailable else {
        throw Issue(message: "当前没有可用的麦克风。请检查音频输入，或选择已有录音。")
      }
      let url = try LocalMedia.newFile(suffix: "wav")
      recordingURL = url
      let audio = try AVAudioRecorder(
        url: url,
        settings: [
          AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: 16_000,
          AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
          AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
      recorder = audio
      guard audio.prepareToRecord() else { throw Issue(message: "无法准备录音文件，请重试。") }
      try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: url.path)
      guard audio.record(forDuration: 59) else { throw Issue(message: "未能启动麦克风，请检查音频输入后重试。") }
      started = Date()
      recording = true
      deadline = Task {
        do { try await Task.sleep(for: .seconds(59)) } catch { return }
        if generation == ticket { finishAtLimit() }
      }
    } catch {
      cancel()
      note = (error as? Issue)?.message ?? "未能开始录制，请检查麦克风后重试。"
    }
  }
  func finish() -> Data? {
    guard recording, let url = recordingURL, let recorder else { return nil }
    let elapsed = Date().timeIntervalSince(started)
    #if DEBUG
    let clock = recorder.currentTime
    let hasInput = !AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty
    #endif
    recorder.stop()
    self.recorder = nil
    deadline?.cancel()
    deadline = nil
    recording = false
    defer {
      deactivateSession()
      try? FileManager.default.removeItem(at: url)
      recordingURL = nil
    }
    do {
      #if DEBUG
      Self.log.notice("finish wallSeconds=\(elapsed) recorderSeconds=\(clock) routedInput=\(hasInput)")
      #endif
      return try Self.recordedAudio(at: url, elapsed: elapsed)
    } catch {
      #if DEBUG
      Self.log.notice("finish unsuccessful wallSeconds=\(elapsed) recorderSeconds=\(clock) bytes=\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) routedInput=\(hasInput)")
      #endif
      note = (error as? Issue)?.message ?? "未能读取录音文件，请重新录制，或选择已有录音。"
      return nil
    }
  }
  static func recordedAudio(at url: URL, elapsed: TimeInterval) throws -> Data {
    let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    let file = try AVAudioFile(forReading: url)
    let rate = file.fileFormat.sampleRate
    let duration = rate > 0 ? Double(file.length) / rate : 0
    #if DEBUG
    log.notice("file sampleSeconds=\(duration) bytes=\(bytes)")
    #endif
    guard bytes <= 4 * 1024 * 1024, duration <= 60 else { throw Issue(message: "录音超过 60 秒或 4 MiB。") }
    guard duration >= 0.2 else {
      throw Issue(message: elapsed < 0.25 ? "录音太短，请至少录制 0.2 秒。" : "没有收到足够的麦克风音频。请检查音频输入，或选择已有录音。")
    }
    return try Data(contentsOf: url)
  }
  private func deactivateSession() {
    guard sessionActive else { return }
    sessionActive = false
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
  func transcribe(_ data: Data, deliver: @escaping (String) -> Void) {
    stopTranscription()
    let ticket = UUID()
    generation = ticket
    transcribing = true
    note = ""
    recognition = Task {
      defer { if generation == ticket { transcribing = false } }
      do {
        let file = try LocalMedia.temporary(data, suffix: data.starts(with: Data("RIFF".utf8)) ? "wav" : "m4a")
        defer { try? FileManager.default.removeItem(at: file) }
        let words = await speech.recognize(file)
        try Task.checkCancellation()
        guard generation == ticket else { return }
        guard let words, !words.trimmed.isEmpty else {
          note = "设备未能转写。原音已保留，可手动填写文字或直接发表。"
          return
        }
        deliver(words)
      } catch {
        if !Task.isCancelled, generation == ticket { note = "语音已保留。可以补充文字或直接发表。" }
      }
    }
  }
  func stopTranscription() {
    recognition?.cancel()
    recognition = nil
    speech.finish(nil)
    transcribing = false
  }
  func cancel() {
    generation = UUID()
    deadline?.cancel()
    stopTranscription()
    recorder?.stop()
    deactivateSession()
    if let recordingURL { try? FileManager.default.removeItem(at: recordingURL) }
    recordingURL = nil
    recorder = nil
    recording = false
    preparing = false
    transcribing = false
  }
}

/// Status belongs to the preview row so the timer never changes the microphone's hit area.
struct VoiceCaptureStatus: View {
  @ObservedObject var capture: VoiceCapture

  var body: some View {
    if capture.recording {
      TimelineView(.periodic(from: capture.started, by: 1)) { clock in
        let seconds = min(59, max(0, Int(clock.date.timeIntervalSince(capture.started))))
        HStack(spacing: 8) {
          Image(systemName: "waveform").accessibilityHidden(true)
          Text("正在录音")
          Text(String(format: "0:%02d", seconds)).monospacedDigit()
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(Color.coral)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-recording-status")
      }
    } else if capture.preparing || capture.transcribing {
      let status = capture.preparing ? "正在准备录音" : "正在转写"
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text(status).font(.caption)
        }.fixedSize(horizontal: true, vertical: false)
        ProgressView().controlSize(.small)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(status)
      .accessibilityIdentifier("voice-progress-status")
    }
  }
}

struct VoiceCaptureControl: View {
  @Binding var text: String
  @Binding var audio: Data?
  @ObservedObject var capture: VoiceCapture
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @State private var importing = false
  var body: some View {
    Button {
      if capture.recording {
        finish()
      } else if let audio {
        if store.languagePreferences.useSpeech { recognize(audio) } else { importing = true }
      } else {
        Task { await capture.begin(finishAtLimit: { finish() }) }
      }
    } label: {
      Image(
        systemName: capture.recording
          ? "stop.circle.fill" : (audio == nil ? "mic" : (store.languagePreferences.useSpeech ? "text.bubble" : "waveform.badge.plus"))
      )
    }
      .buttonStyle(CommentActionStyle(recording: capture.recording))
      .sensoryFeedback(.selection, trigger: capture.recording)
      .accessibilityLabel(capture.recording ? "结束录音" : (audio == nil ? "录制语音评论" : (store.languagePreferences.useSpeech ? "重新转写" : "选择已有录音")))
      .accessibilityIdentifier("voice-record")
      .accessibilityHint("点击录音，长按可导入已有录音。原音可试听和移除。")
      .contextMenu { if !capture.recording { Button("选择已有录音", systemImage: "waveform.badge.plus") { importing = true } } }
      .accessibilityAction(named: "选择已有录音") { importing = true }
      .disabled(capture.preparing || capture.transcribing)
      .fileImporter(isPresented: $importing, allowedContentTypes: [.mpeg4Audio, .wav]) { result in
        do {
          let url = try result.get()
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
          guard size > 0, size <= 4 * 1024 * 1024 else {
            throw Issue(message: "请选择 4 MiB 以内的 M4A 或 WAV 录音。")
          }
          let data = try Data(contentsOf: url)
          let source = try AVAudioPlayer(data: data)
          guard source.duration >= 0.2, source.duration <= 60 else {
            throw Issue(message: "请选择 60 秒以内的录音。")
          }
          audio = data
          recognize(data)
        } catch {
          if (error as NSError).code != NSUserCancelledError { capture.note = userMessage(error) }
        }
      }
      .onChange(of: capture.note) { _, value in
        if !value.isEmpty { UIAccessibility.post(notification: .announcement, argument: value) }
      }
      .alert(
        "语音评论",
        isPresented: Binding(get: { !capture.note.isEmpty }, set: { if !$0 { capture.note = "" } })
      ) {
        Button("好") { capture.note = "" }
      } message: {
        Text(capture.note)
      }
      .onChange(of: store.languagePreferences.useSpeech) { _, allowed in
        if !allowed { capture.stopTranscription(); capture.note = "" }
      }
      .onChange(of: audio == nil) { _, empty in
        if empty { capture.cancel() }
      }
      .onDisappear {
        capture.cancel()
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
        guard let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          value == AVAudioSession.InterruptionType.began.rawValue, capture.recording
        else { return }
        if let value = capture.finish() { audio = value }
      }
      .onChange(of: phase) { _, p in
        if p == .background {
          if capture.recording, let value = capture.finish() { audio = value }
          capture.cancel()
        }
      }
  }
  private func finish() {
    if let data = capture.finish() {
      audio = data
      recognize(data)
    }
  }
  private func recognize(_ data: Data) {
    guard store.languagePreferences.useSpeech else { return }
    let before = text
    capture.transcribe(data) { words in
      guard store.languagePreferences.useSpeech, audio == data, before == text else { return }
      text = before.isEmpty ? words : before + " " + words
    }
  }
}

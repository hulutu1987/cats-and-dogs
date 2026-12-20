import Foundation
import Security
import UIKit
#if CATS_DOGS_PUBLIC
import JavaScriptCore
import AVFAudio
import ImageIO
#endif

// Only successful mutations that can change the signed-in user's eligible
// activity should invalidate their private affinity. In particular, quoting a
// post allowance and generating share links are POST requests but not activity.
enum AffinityMutation {
    static func matches(_ path: String, _ method: String) -> Bool {
        switch method {
        case "POST":
            return path == "posts" || path == "blocks" ||
                (path.hasPrefix("posts/") && (path.hasSuffix("/comments") || path.hasSuffix("/repost")))
        case "PUT":
            return path.hasPrefix("posts/") && (path.hasSuffix("/view") || path.hasSuffix("/reaction"))
        case "PATCH":
            return path.hasPrefix("posts/")
        case "DELETE":
            return path.hasPrefix("posts/") || path.hasPrefix("blocks/")
        default:
            return false
        }
    }
}

@MainActor final class Service {
    let base: URL
    let configurationError: Bool
    #if CATS_DOGS_PUBLIC
    private lazy var live = PublicCommunity(
        invalidated: { [weak self] in self?.expired?() },
        rotated: { [weak self] account in self?.updateCredential(account) }
    )
    #endif
    // Retain established Keychain and draft paths across the upgrade.
    var localNamespace: String {
        #if DEBUG
        return base.absoluteString
        #else
        return base.absoluteString + "|production"
        #endif
    }
    let voiceDurations = VoiceDurationCache()
    var token: String? {
        didSet { if token != oldValue { voiceDurations.clear() } }
    }
    var expired: (() -> Void)?
    var activityChanged: (() -> Void)?
    private let session: URLSession
    // Never consume a connection from the foreground read/write pool for an idle wait.
    private let changes: URLSession
    init() {
        let configured = Bundle.main.object(forInfoDictionaryKey: "CATS_DOGS_API_URL") as? String
        #if CATS_DOGS_PUBLIC
            // The public build never honors a LAN URL, even in Debug.
            let url = configured == PublicCommunity.origin ? configured.flatMap(URL.init(string:)) : nil
            let protocols = ["https"]
        #elseif DEBUG && !CATS_DOGS_ONLINE_TESTING
            let address = ProcessInfo.processInfo.environment["CATS_DOGS_API_URL"] ?? configured
            let url = URL(string: address.flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:8787/v1")
            let protocols = ["https", "http"]
        #else
            let url = configured.flatMap(URL.init(string:))
            let protocols = ["https"]
        #endif
        if let url, let scheme = url.scheme, protocols.contains(scheme), url.host != nil,
            url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        {
            base = url
            configurationError = false
        } else {
            base = URL(fileURLWithPath: "/")
            configurationError = true
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 12
        session = URLSession(configuration: configuration)
        let live = URLSessionConfiguration.ephemeral
        live.urlCache = nil
        live.httpCookieStorage = nil
        live.requestCachePolicy = .reloadIgnoringLocalCacheData
        live.timeoutIntervalForRequest = TimeInterval(RevisionWait.seconds + 4)
        live.timeoutIntervalForResource = TimeInterval(RevisionWait.seconds + 6)
        changes = URLSession(configuration: live)
    }
    func call<T: Decodable>(
        _ path: String, _ method: String = "GET", _ body: [String: Any]? = nil,
        query: [URLQueryItem] = []
    ) async throws -> T {
        guard !configurationError else { throw Issue(message: "此构建尚未配置有效的服务地址。") }
        let owner = token
        #if CATS_DOGS_PUBLIC
        let data = try await live.request(path, method: method, body: body ?? [:], query: query)
        #else
        let endpoint = base.appendingPathComponent(path)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw Issue(message: "服务地址无效。")
        }
        if !query.isEmpty {
            components.queryItems = query
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw Issue(message: "服务地址无效。") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        let containsMedia = body?["attachments"] != nil || body?["videoBase64"] != nil || body?["imageBase64"] != nil
        if containsMedia { request.timeoutInterval = 120 }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data = try await send(request)
        #endif
        let result = try JSONDecoder().decode(T.self, from: data)
        if owner != nil, token == owner, AffinityMutation.matches(path, method) { activityChanged?() }
        return result
    }
    func bytes(path: String) async throws -> Data {
        guard path.hasPrefix("/v1/media/"), !path.contains(".."),
            let url = URL(string: path, relativeTo: base)?.absoluteURL,
            url.host == base.host, url.port == base.port, url.scheme == base.scheme
        else {
            throw Issue(message: "媒体地址无效。")
        }
        #if CATS_DOGS_PUBLIC
        return try await live.request(String(path.dropFirst(4)), method: "GET", body: [:], query: [])
        #else
        return try await send(URLRequest(url: url))
        #endif
    }
    func pauseRealtime() {
        #if CATS_DOGS_PUBLIC
        live.pause()
        #endif
    }
    func resumeRealtime() {
        #if CATS_DOGS_PUBLIC
        live.resume()
        #endif
    }
    func prepareForPublishing() {
        #if CATS_DOGS_PUBLIC
        live.prepareWriter()
        #endif
    }
    func nextRevision(after revision: Int) async throws -> Revision {
        guard !configurationError, revision >= 0, token != nil else {
            throw Issue(message: "暂时无法检查更新。")
        }
        #if CATS_DOGS_PUBLIC
        return try await live.revision(after: revision)
        #else
        guard var components = URLComponents(url: base.appendingPathComponent("revision"), resolvingAgainstBaseURL: false) else {
            throw Issue(message: "暂时无法检查更新。")
        }
        components.queryItems = RevisionWait.query(after: revision)
        guard let url = components.url else { throw Issue(message: "服务地址无效。") }
        let data = try await send(URLRequest(url: url), using: changes)
        return try JSONDecoder().decode(Revision.self, from: data)
        #endif
    }
    private func send(_ initial: URLRequest, using transport: URLSession? = nil) async throws -> Data {
        let current = token
        var request = initial
        if let current { request.setValue("Bearer " + current, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await (transport ?? session).data(for: request)
        try Task.checkCancellation()
        guard current == token else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw Issue(message: "服务暂不可用。") }
        guard 200..<300 ~= http.statusCode else {
            if http.statusCode == 401, current != nil { expired?() }
            var failure = (try? JSONDecoder().decode(ServiceError.self, from: data))
                ?? ServiceError(message: "操作未完成，请重新加载。", error: nil)
            failure.httpStatus = http.statusCode
            throw failure
        }
        return data
    }
    private var keychainItem: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Bundle.main.bundleIdentifier ?? "catsdogs",
            kSecAttrAccount as String: localNamespace,
        ]
    }
    var cachedBytes: Int {
        #if CATS_DOGS_PUBLIC
        return live.cachedBytes
        #else
        return 0
        #endif
    }
    func clearMediaCache() {
        voiceDurations.clear()
        #if CATS_DOGS_PUBLIC
        live.clearMediaCache()
        #endif
    }
    func restoreToken() -> String? {
        var query = keychainItem
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        #if CATS_DOGS_PUBLIC
        return live.restore(data)
        #else
        return String(data: data, encoding: .utf8)
        #endif
    }
    func saveToken(_ value: String?) {
        #if CATS_DOGS_PUBLIC
        // Store.enter clears the previous session *before* saving a newly authenticated one.
        if token != nil && value == nil { live.signOut() }
        #endif
        token = value
        SecItemDelete(keychainItem as CFDictionary)
        if let value {
            var item = keychainItem
            #if CATS_DOGS_PUBLIC
            guard let data = live.credential(for: value) else { return }
            item[kSecValueData as String] = data
            #else
            item[kSecValueData as String] = Data(value.utf8)
            #endif
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }
    #if CATS_DOGS_PUBLIC
    private func updateCredential(_ data: Data) {
        guard token != nil else { return }
        SecItemUpdate(keychainItem as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    }
    #endif
}

/// Allow one quick replacement of a dropped event stream. Repeated failures
/// must reach Store so that it hides unavailable data and backs off normally.
struct EventStreamRecovery {
    private var lastRetry: ContinuousClock.Instant?

    mutating func retry(_ error: Error, at now: ContinuousClock.Instant = .now) -> Bool {
        guard let code = (error as? URLError)?.code,
              code == .networkConnectionLost || code == .timedOut else { return false }
        if let lastRetry, lastRetry.duration(to: now) < .seconds(10) { return false }
        lastRetry = now
        return true
    }

    static func isRootSnapshot(_ payload: String) -> Bool {
        guard let packet = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              packet["path"] as? String == "/", packet["patch"] == nil else { return false }
        return packet["data"] is [String: Any] || packet["data"] is NSNull
    }
}

#if CATS_DOGS_PUBLIC
// Firebase REST is deliberately confined to this development configuration. Runtime
// credentials stay in Keychain and never enter the JavaScript application model.

// A microphone recording is a 16 kHz mono WAV. Leave it intact for local playback,
// transcription and draft recovery. Only the public comment request needs AAC.
private enum PublicVoice {
    private static let invalid = Issue(message: "无法处理这段语音，请重新录制或选择 60 秒以内的 M4A 或 WAV。")
    private static let oversized = Issue(message: "公网语音不能超过 512 KiB，请缩短录音后再试。")

    static func prepare(_ string: String) throws -> String {
        guard string.utf8.count <= 5_592_408, let original = Data(base64Encoded: string), !original.isEmpty else { throw invalid }
        let bytes: Data
        if original.starts(with: "RIFF".utf8), original.dropFirst(8).starts(with: "WAVE".utf8) {
            do { bytes = try encode(original) }
            catch is CancellationError { throw CancellationError() }
            catch { throw invalid }
        } else {
            bytes = original
        }
        guard bytes.count <= 524_288 else { throw oversized }
        let encoded = bytes.base64EncodedString()
        // Same ftyp/M4A major-brand check as the public test database rule.
        guard encoded.hasPrefix("AAAA"), encoded.dropFirst(5).hasPrefix("GZ0eXBNNEEg") else { throw invalid }
        return encoded
    }

    private static func encode(_ wav: Data) throws -> Data {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let source = folder.appendingPathComponent("input.wav")
        let output = folder.appendingPathComponent("voice.m4a")
        try wav.write(to: source, options: [.atomic, .completeFileProtection])
        try autoreleasepool {
            let input = try AVAudioFile(forReading: source)
            let format = input.processingFormat
            guard input.length > 0, input.length <= 4_194_304, (1...2).contains(format.channelCount),
                  format.sampleRate > 0 else { throw invalid }
            let duration = Double(input.length) / format.sampleRate
            guard (0.2...60).contains(duration),
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length)) else { throw invalid }
            try input.read(into: pcm)
            try Task.checkCancellation()
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000,
                AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant
            ]
            let encoder = try AVAudioFile(forWriting: output, settings: settings)
            if format == encoder.processingFormat {
                try encoder.write(from: pcm)
            } else {
                // Imported WAV files may be stereo or have a different sample rate.
                guard let converter = AVAudioConverter(from: format, to: encoder.processingFormat),
                      let mono = AVAudioPCMBuffer(pcmFormat: encoder.processingFormat,
                                                  frameCapacity: AVAudioFrameCount(duration * 16_000) + 4096)
                else { throw invalid }
                var supplied = false
                var problem: NSError?
                let result = converter.convert(to: mono, error: &problem) { _, status in
                    if supplied { status.pointee = .endOfStream; return nil }
                    supplied = true
                    status.pointee = .haveData
                    return pcm
                }
                guard result != .error, problem == nil, mono.frameLength > 0 else { throw invalid }
                try encoder.write(from: mono)
            }
        }
        return try Data(contentsOf: output)
    }
}


private final class DatabaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard response.statusCode == 307, let url = request.url,
              url.scheme == "https", let host = url.host?.lowercased(),
              host.hasSuffix(".firebaseio.com") || host.hasSuffix(".firebasedatabase.app"),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor private final class PublicCommunity {
    typealias Object = [String: Any]
    static let origin = "https://catsdogs-example-default-rtdb.firebaseio.com"
    private struct Account: Codable {
        let uid, email, refresh: String
    }
    private let transport: URLSession
    private let streaming: URLSession
    private let mediaTransport: URLSession
    private var databaseClock = DatabaseClock()
    private var link = SubscriptionState()
    private var recoveryRead: Task<Void, Never>?
    private var warmup: Task<Void, Never>?
    private var lastWriteConnection: ContinuousClock.Instant?
    private var handshake: UUID?
    private var handshakeTimeout: Task<Void, Never>?
    private var recovery = EventStreamRecovery()
    private let invalidated: () -> Void
    private let rotated: (Data) -> Void
    private let settings = Bundle.main.object(forInfoDictionaryKey: "CatsDogsLive") as? Object
    private var context: JSContext?
    private var account: Account?
    private var access = ""
    private var expires = Date.distantPast
    private var generation = UUID()
    private var refresh: Task<String, Error>?
    private var stream: Task<Void, Never>?
    private var status: Revision?
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
    private struct WriteReceipt {
        let owner: String
        let operation: String
        let requestID: String?
        let kind: String?
        let committed: AsyncStream<Double>.Continuation

        func timestamp(in event: Object) -> Double? {
            guard event["uid"] as? String == owner, event["op"] as? String == operation,
                  event["requestId"] as? String == requestID, event["blob"] as? String == kind,
                  let ms = event["created"] as? Double, ms.isFinite, ms >= 1_000_000_000_000, ms.rounded() == ms
            else { return nil }
            return ms / 1000
        }
    }
    private struct ApprovedImage {
        let id: String
        let encoded: String
        let data: Data
    }
    private var lastImage: ApprovedImage?
    private var cacheGeneration = UUID()
    var cachedBytes: Int { (lastImage?.data.count ?? 0) + (lastImage?.encoded.utf8.count ?? 0) }
    func clearMediaCache() {
        cacheGeneration = UUID()
        lastImage = nil
    }
    private var writeReceipts: [String: WriteReceipt] = [:]
    private var streamError: Error?

    private let unavailable = Issue(message: "公网测试服务配置有误，请重新安装测试版。")
    private let malformed = Issue(message: "公网服务返回的数据无法读取。")
    private let restricted = Issue(message: "此账号没有访问权限，请使用已获邀请的测试账号。")

    init(invalidated: @escaping () -> Void, rotated: @escaping (Data) -> Void) {
        self.invalidated = invalidated
        self.rotated = rotated
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        transport = URLSession(configuration: config, delegate: DatabaseRedirects(), delegateQueue: nil)
        // Large images must not queue in front of a commit or the foreground read.
        config.httpMaximumConnectionsPerHost = 6
        mediaTransport = URLSession(configuration: config, delegate: DatabaseRedirects(), delegateQueue: nil)
        // An idle half-open stream must not keep returning the old revision
        // indefinitely. Server keep-alives also count as incoming data.
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 3600
        streaming = URLSession(configuration: config, delegate: DatabaseRedirects(), delegateQueue: nil)

    }
    deinit {
        mediaTransport.invalidateAndCancel()
        transport.invalidateAndCancel()
        streaming.invalidateAndCancel()
    }

    func signOut() {
        generation = UUID()
        refresh?.cancel()
        refresh = nil
        stopListening()
        databaseClock = DatabaseClock()
        lastWriteConnection = nil
        account = nil
        lastImage = nil
        context = nil
        access = ""
        expires = .distantPast
    }
    func restore(_ data: Data) -> String? {
        signOut()
        guard let stored = try? JSONDecoder().decode(Account.self, from: data),
              !stored.refresh.isEmpty, !stored.uid.isEmpty else { return nil }
        account = stored
        return stored.refresh
    }
    func credential(for token: String) -> Data? {
        guard let account, account.refresh == token else { return nil }
        return try? JSONEncoder().encode(account)
    }

    private func authentication(_ action: String, fields: Object) async throws -> Object {
        guard let key = settings?["apiKey"] as? String, !key.isEmpty else { throw unavailable }
        var components = URLComponents()
        let renewal = action == "token"
        components.scheme = "https"
        components.host = renewal ? "securetoken.googleapis.com" : "identitytoolkit.googleapis.com"
        components.path = "/v1/" + action
        components.queryItems = [URLQueryItem(name: "key", value: key)]
        guard let url = components.url else { throw unavailable }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        if renewal {
            var form = URLComponents()
            form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value as? String) }
            req.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else {
            req.httpBody = try JSONSerialization.data(withJSONObject: fields)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let ticket = generation
        let (bytes, response) = try await transport.data(for: req)
        try Task.checkCancellation()
        guard generation == ticket else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse,
              let result = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw malformed }
        if 200..<300 ~= http.statusCode { return result }
        let message = (result["error"] as? Object)?["message"] as? String ?? ""
        switch message.split(separator: " ").first {
        case "EMAIL_EXISTS": throw Issue(message: "此邮箱已注册，可直接登录。")
        case "WEAK_PASSWORD": throw Issue(message: "请设置至少 6 位的密码。")
        case "INVALID_EMAIL": throw Issue(message: "邮箱格式有误。")
        case "TOO_MANY_ATTEMPTS_TRY_LATER", "QUOTA_EXCEEDED": throw Issue(message: "请求过多，请稍后重试。")
        case "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD", "EMAIL_NOT_FOUND": throw Issue(message: "邮箱或密码错误。")
        case "INVALID_REFRESH_TOKEN", "USER_DISABLED", "USER_NOT_FOUND", "TOKEN_EXPIRED", "INVALID_GRANT":
            if renewal { invalidated() }
            throw Issue(message: "登录已过期，请重新登录。")
        default: throw Issue(message: "账号服务暂不可用，请稍后重试。")
        }
    }

    private func bearer() async throws -> String {
        if !access.isEmpty, expires.timeIntervalSinceNow > 70 { return access }
        if let refresh { return try await refresh.value }
        guard let saved = account else { throw CancellationError() }
        let ticket = generation
        let task = Task { @MainActor in
            let result = try await authentication("token", fields: ["grant_type": "refresh_token", "refresh_token": saved.refresh])
            try Task.checkCancellation()
            guard self.generation == ticket else { throw CancellationError() }
            guard result["user_id"] as? String == saved.uid, let id = result["id_token"] as? String,
                  let next = result["refresh_token"] as? String, !id.isEmpty, !next.isEmpty else { throw self.malformed }
            if next != saved.refresh {
                self.account = Account(uid: saved.uid, email: saved.email, refresh: next)
                if let data = self.credential(for: next) { self.rotated(data) }
            }
            self.access = id
            self.expires = Date().addingTimeInterval(Double(result["expires_in"] as? String ?? "") ?? 3600)
            return id
        }
        refresh = task
        defer { if ticket == generation { refresh = nil } }
        return try await task.value
    }

    private func configureModel() throws {
        guard context == nil else { return }
        guard let account, settings?["projectId"] as? String == "catsdogs-example",
              let script = settings?["logic"] as? Data, let source = String(data: script, encoding: .utf8),
              let engine = JSContext() else { throw unavailable }
        engine.evaluateScript(source)
        guard engine.exception == nil else { throw unavailable }
        context = engine
        _ = try run("liveReset", json(["uid": account.uid, "email": account.email]))
    }

    private func json(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
    }
    private func run(_ name: String, _ input: String) throws -> Object {
        guard let context else { throw unavailable }
        context.exception = nil
        guard let method = context.objectForKeyedSubscript(name), !method.isUndefined,
              let value = method.call(withArguments: [input]), context.exception == nil,
              value.isString, let text = value.toString(),
              let output = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object else { throw malformed }
        return output
    }

    private func databaseURL(_ path: String, token: String, silent: Bool = false) throws -> URL {
        var url = URLComponents(string: Self.origin)!
        url.path = path.isEmpty ? "/live.json" : "/live/" + path + ".json"
        url.queryItems = [URLQueryItem(name: "auth", value: token)]
        if silent { url.queryItems?.append(URLQueryItem(name: "print", value: "silent")) }
        guard let result = url.url else { throw unavailable }
        return result
    }

    private func notifyListeners() {
        for listener in listeners.values { listener.yield(()) }
    }
    func pause() {
        guard !link.paused else { return }
        stopListening(paused: true)
    }
    func resume() {
        guard link.paused else { return }
        link.reset(paused: false)
        guard account != nil else { return }
        subscribe()
    }
    private func cancelHandshakeTimers() {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        recoveryRead?.cancel()
        recoveryRead = nil
    }
    private func stopListening(paused: Bool = false) {
        link.reset(paused: paused)
        recovery = EventStreamRecovery()
        cancelHandshakeTimers()
        handshake = nil
        warmup?.cancel()
        warmup = nil
        stream?.cancel()
        // A PATCH already in flight can still be acknowledged after a short suspension.
        if !paused {
            for receipt in writeReceipts.values { receipt.committed.finish() }
            writeReceipts.removeAll()
        }
        stream = nil
        status = nil
        streamError = nil
        notifyListeners()
    }
    private func loadSnapshot(_ payload: String) throws {
        let output = try run("liveApply", payload)
        guard let number = output["revision"] as? Int else { throw malformed }
        let next = Revision(revision: number, trendAccess: output["trendAccess"] as? String)
        let changed = status?.revision != number || status?.trendAccess != next.trendAccess
        status = next
        if changed { notifyListeners() }
    }
    // Pay for at most one small authenticated read before publishing. This is
    // separate from the media connections and does not reserve a publishing slot.
    func prepareWriter() {
        guard account != nil, !link.paused, warmup == nil else { return }
        if let lastWriteConnection, lastWriteConnection.duration(to: .now) < .seconds(40) { return }
        let id = link.id
        warmup = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if link.accepts(id) { warmup = nil } }
            guard link.accepts(id) else { return }
            _ = try? await transfer("events/0", timeout: 3)
        }
    }

    // During reconnection SSE and a single delayed GET race for the initial
    // authorised snapshot. Never let the slower request overwrite newer events.
    private func recoverIfLate(_ connection: UUID, ticket: UUID, immediately: Bool) {
        recoveryRead = Task { @MainActor [weak self] in
            do {
                if !immediately { try await Task.sleep(for: .milliseconds(240)) }
                try Task.checkCancellation()
                guard let self, self.link.accepts(ticket), self.handshake == connection, self.status == nil else { return }
                let data = try await self.transfer("events", timeout: 3)
                try Task.checkCancellation()
                guard self.link.accepts(ticket), self.handshake == connection, self.status == nil,
                      let root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? Object
                else { return }
                try self.configureModel()
                let payload = try self.json(["path": "/", "data": root])
                try self.loadSnapshot(payload)
                if !self.writeReceipts.isEmpty { self.confirmWrite(payload) }
                // The existing stream may already have queued a stale initial put.
                // Replace it without discarding this freshly verified snapshot.
                self.stream?.cancel()
                self.stream = nil
                self.handshake = nil
                self.cancelHandshakeTimers()
                self.subscribe()
            } catch { /* A slow or unavailable fallback never replaces a working stream. */ }
        }
    }
    private func streamEnded(_ error: Error, allowRetry: Bool) {
        cancelHandshakeTimers()
        handshake = nil
        stream?.cancel()
        stream = nil
        // Never satisfy a request using data from the disconnected stream.
        status = nil
        if allowRetry && recovery.retry(error) {
            subscribe(reconnecting: true)
            return
        }
        streamError = error
        notifyListeners()
    }

    private func subscribe(reconnecting: Bool = false) {
        guard stream == nil, !link.paused else { return }
        let ticket = generation
        let lifetime = link.id
        streamError = nil
        stream = Task { @MainActor [self] in
            do {
                var renewed = false
                while !Task.isCancelled, generation == ticket {
                    let token = try await bearer()
                    try Task.checkCancellation()
                    guard link.accepts(lifetime) else { return }
                    let connection = UUID()
                    handshake = connection
                    // Bound startup independently of the caller's revision timer.
                    // A failed GET cannot leave us waiting for the idle SSE timeout.
                    cancelHandshakeTimers()
                    handshakeTimeout = Task { @MainActor [weak self] in
                        do { try await Task.sleep(for: .milliseconds(reconnecting ? 1500 : 4500)) }
                        catch { return }
                        guard let self, self.link.accepts(lifetime), self.handshake == connection else { return }
                        self.streamEnded(URLError(.timedOut), allowRetry: false)
                    }
                    if status == nil {
                        recoverIfLate(connection, ticket: lifetime, immediately: reconnecting)
                    }
                    var query = URLRequest(url: try databaseURL("events", token: token))
                    query.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await streaming.bytes(for: query)
                    defer { bytes.task.cancel() }
                    try Task.checkCancellation()
                    guard link.accepts(lifetime), handshake == connection else { return }
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        if (response as? HTTPURLResponse)?.statusCode == 401, !renewed {
                            cancelHandshakeTimers()
                            handshake = nil
                            status = nil
                            renewed = true
                            expires = .distantPast
                            continue
                        }
                        throw restricted
                    }
                    databaseClock.observe(http.value(forHTTPHeaderField: "Date"))
                    try Task.checkCancellation()
                    try configureModel()
                    var event = "", fresh = true, reconnect = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard generation == ticket, link.accepts(lifetime), handshake == connection else { throw CancellationError() }
                        if line.hasPrefix("event:") {
                            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            // RTDB sends one JSON line per named event, including the initial root put.
                            switch event {
                            case "put", "patch":
                                let raw = String(line.dropFirst(5))
                                guard !fresh || (event == "put" && EventStreamRecovery.isRootSnapshot(raw))
                                else { throw malformed }
                                if event == "patch" {
                                    // A root patch contains only changed keys. It must never replace the full history.
                                    guard var patch = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? Object else { throw malformed }
                                    patch["patch"] = true
                                    try loadSnapshot(json(patch))
                                } else {
                                    try loadSnapshot(raw)
                                }
                                if !writeReceipts.isEmpty { confirmWrite(raw) }
                                if fresh { cancelHandshakeTimers() }
                                fresh = false
                                renewed = false
                            case "cancel": throw restricted
                            case "auth_revoked":
                                guard !renewed else { throw restricted }
                                renewed = true
                                expires = .distantPast
                                reconnect = true
                            default: break
                            }
                            event = ""
                            if reconnect || expires.timeIntervalSinceNow < 70 {
                                reconnect = true
                                break
                            }
                        }
                    }
                    try Task.checkCancellation()
                    guard link.accepts(lifetime), handshake == connection else { return }
                    if !reconnect { throw URLError(.networkConnectionLost) }
                    cancelHandshakeTimers()
                    handshake = nil
                    status = nil
                }
            } catch {
                guard !Task.isCancelled, generation == ticket, link.accepts(lifetime) else { return }
                streamEnded(error, allowRetry: handshake != nil)
            }
        }
    }

    // Each caller owns an independent timeout. Waiting for a revision never blocks writing.
    private func current(after previous: Int? = nil) async throws -> Revision {
        try Task.checkCancellation()
        guard account != nil else { throw Issue(message: "请登录后继续。") }
        guard !link.paused else { throw CancellationError() }
        let linkID = link.id
        subscribe()
        if let status, status.revision != previous { return status }
        let ticket = generation
        let key = UUID()
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        listeners[key] = continuation
        let timer = Task {
            do { try await Task.sleep(for: .seconds(previous == nil ? 5 : RevisionWait.seconds)) }
            catch { return }
            continuation.finish()
        }
        defer {
            timer.cancel()
            continuation.finish()
            listeners[key] = nil
        }
        for await _ in events {
            try Task.checkCancellation()
            guard generation == ticket, link.accepts(linkID) else { throw CancellationError() }
            if let streamError { throw streamError }
            if let status, status.revision != previous { return status }
            guard stream != nil else { throw CancellationError() }
        }
        try Task.checkCancellation()
        guard ticket == generation, link.accepts(linkID) else { throw CancellationError() }
        if let status { return status }
        if let streamError { throw streamError }
        throw URLError(.timedOut)
    }

    func revision(after previous: Int) async throws -> Revision {
        try await current(after: previous)
    }

    // Only a server event applied to the current session can confirm the commit time.
    // Reconnection may deliver the same event as part of a full root snapshot.
    private func confirmWrite(_ payload: String) {
        guard let packet = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? Object,
              let path = packet["path"] as? String, let content = packet["data"] as? Object else { return }
        for (id, receipt) in writeReceipts {
            let candidate = path == "/" ? content[id] as? Object : (path == "/" + id ? content : nil)
            guard let event = candidate, let timestamp = receipt.timestamp(in: event) else { continue }
            writeReceipts[id] = nil
            receipt.committed.yield(timestamp)
            receipt.committed.finish()
        }
    }

    // A silent PATCH can succeed just as the live connection drops. One read of
    // this exact event recovers the server timestamp without resubmitting either path.
    private func verifyWrite(_ id: String, session: UUID) async {
        do {
            try await Task.sleep(for: .milliseconds(250))
            guard generation == session, let receipt = writeReceipts[id], account?.uid == receipt.owner else { return }
            let data = try await transfer("events/" + id)
            try Task.checkCancellation()
            guard generation == session, writeReceipts[id] != nil, account?.uid == receipt.owner,
                  let event = try JSONSerialization.jsonObject(with: data) as? Object,
                  let timestamp = receipt.timestamp(in: event) else { return }
            if status != nil, !link.paused { try loadSnapshot(json(["path": "/" + id, "data": event])) }
            writeReceipts[id] = nil
            receipt.committed.yield(timestamp)
            receipt.committed.finish()
        } catch {
            // The original stream may still recover before the existing deadline.
        }
    }

    private func commit(_ event: Object, id: String, blob: String?, extra: Object) async throws -> Double {
        // Extra paths come only from the bundled projection. Never accept arbitrary
        // destinations or permit an auxiliary mutation to overwrite the event.
        let namespaces: Set<String> = ["limits", "names", "handles", "blocks", "receipts"]
        let kind = event["blob"] as? String
        guard (kind == nil) == (blob == nil), extra.keys.allSatisfy({ key in
            let parts = key.components(separatedBy: "/")
            if parts.first == "gallery" {
                guard parts.count == 3, parts[1] == id, id.range(of: "^[1-9][0-9]{15}$", options: .regularExpression) != nil,
                      let index = Int(parts[2]), (0...8).contains(index), parts[2] == String(index),
                      let op = event["op"] as? String, op == "post" || op == "edit",
                      let type = event["m" + parts[2]] as? String, type == "image" || type == "video",
                      let payload = extra[key] as? String, payload.utf8.count <= 699_052,
                      let data = Data(base64Encoded: payload), !data.isEmpty, data.count <= 524_288
                else { return false }
                return true
            }
            return parts.count >= 2 && namespaces.contains(parts[0]) &&
                parts.allSatisfy { !$0.isEmpty && $0.rangeOfCharacter(from: CharacterSet(charactersIn: ".#$[]").union(.controlCharacters)) == nil }
        }) else { throw malformed }
        guard let owner = account?.uid, event["uid"] as? String == owner,
              let operation = event["op"] as? String,
              writeReceipts[id] == nil else { throw malformed }
        let ticket = generation
        // Register before writing: the event stream may beat the HTTP response.
        let (timestamps, signal) = AsyncStream<Double>.makeStream(bufferingPolicy: .bufferingNewest(1))
        writeReceipts[id] = WriteReceipt(owner: owner, operation: operation,
                                         requestID: event["requestId"] as? String, kind: kind, committed: signal)
        defer {
            signal.finish()
            if generation == ticket { writeReceipts[id] = nil }
        }
        var update = extra
        update["events/" + id] = event
        if let blob { update["media/" + id] = blob }
        do { _ = try await transfer("", write: update) }
        catch let refused as ServiceError where refused.error == "write_denied" {
            var problem = refused
            if operation == "profile" {
                problem = ServiceError(message: "昵称已被使用或不可用，请换一个昵称。", error: "nickname_taken")
                problem.httpStatus = 409
            } else if extra.keys.contains(where: { $0.hasPrefix("gallery/") }) {
                problem = ServiceError(message: "请检查发布次数，并确认每件图片和视频已通过预审。", error: "media_review_required")
                problem.httpStatus = 403
            } else if operation == "post" || operation == "repost" {
                if kind == "image" || event["imageRef"] != nil {
                    problem = ServiceError(message: "请检查发布次数，并确认图片已获审核通过。", error: "image_rejected")
                    problem.httpStatus = 403
                } else {
                    problem = ServiceError(message: "发布次数已变化，请刷新后重试。", error: "quota_exhausted")
                    problem.httpStatus = 429
                }
            }
            throw problem
        }
        let verification = Task { @MainActor in await self.verifyWrite(id, session: ticket) }
        defer { verification.cancel() }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            signal.finish()
        }
        defer { timeout.cancel() }
        for await timestamp in timestamps {
            try Task.checkCancellation()
            guard ticket == generation else { throw CancellationError() }
            return timestamp
        }
        try Task.checkCancellation()
        guard ticket == generation else { throw CancellationError() }
        throw Issue(message: "未收到提交回执，请刷新核对后再操作。")
    }

    private func transfer(_ path: String, write: Any? = nil, timeout: TimeInterval? = nil) async throws -> Data {
        let ticket = generation
        let token = try await bearer()
        try Task.checkCancellation()
        guard generation == ticket else { throw CancellationError() }
        // A silent multi-location PATCH commits the event together with its indexes and optional media.
        let silent = write != nil && path.isEmpty
        var req = URLRequest(url: try databaseURL(path, token: token, silent: silent))
        if let write {
            req.httpMethod = silent ? "PATCH" : "PUT"
            req.httpBody = try JSONSerialization.data(withJSONObject: write, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let media = path.hasPrefix("gallery/") || path.hasPrefix("media/")
        let client = media ? mediaTransport : transport
        if let timeout { req.timeoutInterval = timeout }
        let (data, response) = try await client.data(for: req)
        try Task.checkCancellation()
        guard generation == ticket else { throw CancellationError() }
        guard let http = response as? HTTPURLResponse else { throw malformed }
        guard (200..<300).contains(http.statusCode) else {
            let denied = http.statusCode == 403 || (http.statusCode == 401 &&
                String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("permission denied"))
            if denied, write != nil {
                if path.hasPrefix("shared/") {
                    throw Issue(message: "公开链接暂不可用。请重试，或关闭「附带公开链接」后分享卡片。")
                }
                var failure = ServiceError(message: "服务未允许发布此内容，请检查账号权限和附件限制。", error: "write_denied")
                failure.httpStatus = http.statusCode
                throw failure
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                expires = .distantPast
                throw Issue(message: "无法访问或写入这项测试内容，请检查账号权限和内容限制。")
            }
            throw Issue(message: "无法确认请求结果，请检查网络并刷新。")
        }
        if !media {
            lastWriteConnection = .now
            databaseClock.observe(http.value(forHTTPHeaderField: "Date"))
        }
        return data
    }

    private func key(_ candidate: Any?) throws -> String {
        let value = candidate as? String ?? (candidate as? NSNumber)?.stringValue ?? ""
        guard value.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else { throw malformed }
        return value
    }

    func request(_ path: String, method: String, body: Object, query: [URLQueryItem]) async throws -> Data {
        if path == "auth/logout", method == "POST" {
            signOut()
            return Data("{}".utf8)
        }
        if path == "auth/reset", method == "POST" {
            guard let email = body["email"] as? String else { throw Issue(message: "请填写邮箱。") }
            _ = try await authentication("accounts:sendOobCode", fields: ["requestType": "PASSWORD_RESET", "email": email])
            return Data("{}".utf8)
        }
        if path == "me", method == "DELETE" {
            throw Issue(message: "此邀请测试暂不支持自助删除，请联系测试管理员。")
        }
        let login = path == "auth/register" || path == "auth/login"
        if login {
            guard method == "POST", let email = body["email"] as? String, let password = body["password"] as? String else {
                throw Issue(message: "请填写邮箱和密码。")
            }
            signOut()
            let action = path == "auth/register" ? "accounts:signUp" : "accounts:signInWithPassword"
            let identity = try await authentication(action, fields: ["email": email, "password": password, "returnSecureToken": true])
            guard let id = identity["localId"] as? String, let refresh = identity["refreshToken"] as? String,
                  let bearer = identity["idToken"] as? String, !id.isEmpty, !refresh.isEmpty, !bearer.isEmpty else { throw malformed }
            self.account = Account(uid: id, email: identity["email"] as? String ?? email, refresh: refresh)
            access = bearer
            expires = Date().addingTimeInterval(Double(identity["expiresIn"] as? String ?? "") ?? 3600)
        }
        let ticket = generation
        do {
            let lifetime = link.id
            _ = try await current()
            if path == "trends", databaseClock.milliseconds() == nil {
                _ = try? await transfer("events/0", timeout: 3)
                try Task.checkCancellation()
                _ = try await current()
            }
            guard ticket == generation, link.accepts(lifetime), let account else { throw CancellationError() }
            var route = URLComponents()
            route.path = "/v1/" + path
            if !query.isEmpty {
                route.queryItems = query
                route.percentEncodedQuery = route.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            }
            guard let url = route.string else { throw malformed }
            var clean = login ? body.filter {
                $0.key == "name" || (path == "auth/register" && $0.key == "avatar")
            } : body.filter {
                !["token", "password", "recoveryCode", "idToken", "refreshToken"].contains($0.key)
            }
            if method == "POST", path.hasSuffix("/comments"), let audio = clean["audioBase64"] as? String {
                let encoded = try await Task.detached(priority: .userInitiated) { try PublicVoice.prepare(audio) }.value
                try Task.checkCancellation()
                guard generation == ticket else { throw CancellationError() }
                clean["audioBase64"] = encoded
            }
            var request: Object = ["path": url, "method": method, "body": clean]
            if path == "trends" {
                guard let now = databaseClock.milliseconds() else { throw Issue(message: "未能校准榜单时间，请稍后重试。") }
                request["serverTimeMs"] = now
            } else if (method == "GET" && path == "posts") || (method == "PUT" && path.hasSuffix("/view")),
                      let now = databaseClock.milliseconds() {
                request["serverTimeMs"] = now
            }
            if method == "POST", path == "posts", let image = lastImage,
               clean["imageBase64"] != nil || (clean["attachments"] as? [Object])?.isEmpty == false {
                request["cachedImage"] = ["id": image.id, "data": image.encoded]
            }
            let export = method == "POST" && path.hasSuffix("/share-link")
            let shareID = export ? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() : ""
            if export { request["publicToken"] = shareID }
            let response = try run("liveRequest", json(request))
            guard let code = response["status"] as? Int else { throw malformed }
            var result = response["body"] as? Object ?? [:]
            guard (200..<300).contains(code) else {
                var failure = ServiceError(message: result["message"] as? String ?? "此操作暂不可用。", error: result["error"] as? String)
                failure.httpStatus = code
                failure.attachmentIndex = result["attachmentIndex"] as? Int
                throw failure
            }
            if path == "trends", let time = request["serverTimeMs"] as? Int64, !DatabaseClock.validBoard(result, at: time) {
                throw Issue(message: "榜单时间不一致，请稍后重试。")
            }
            if export {
                guard let page = response["publicPage"] as? Object,
                      result["url"] as? String == "https://catsdogs-example.web.app/p/" + shareID else { throw malformed }
                _ = try await transfer("shared/" + shareID, write: page)
            }
            if let event = response["event"] as? Object {
                let id = try key(response["id"])
                let blob = response["blob"] as? String
                let extra = response["extraWrites"] as? Object
                if blob != nil || extra != nil {
                    if let raw = blob {
                        guard raw.utf8.count <= 699_052, let payload = Data(base64Encoded: raw), payload.count <= 524_288 else {
                            throw Issue(message: "测试附件不能大于 512 KiB。")
                        }
                    }
                    let stamp = try await commit(event, id: id, blob: blob, extra: extra ?? [:])
                    if ["post", "comment", "repost"].contains(event["op"] as? String ?? ""),
                       result["id"] as? String == id {
                        result["createdAt"] = stamp
                    }
                } else {
                    let bytes = try await transfer("events/" + id, write: event)
                    guard let saved = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw malformed }
                    // A delayed write acknowledgement must never stand in for the
                    // new foreground connection's complete, authorized snapshot.
                    if link.accepts(lifetime), status != nil {
                        try loadSnapshot(json(["path": "/" + id, "data": saved]))
                    }
                    // Correct only newly created rows. An edit or a reaction must
                    // retain the original post's creation timestamp.
                    if result["id"] as? String == id, result["createdAt"] != nil,
                       let stamp = saved["created"] as? Double, stamp.isFinite, stamp > 0 {
                        result["createdAt"] = stamp / 1000
                    }
                }
            }
            if path.hasPrefix("media/"), method == "GET" {
                let mediaID = try key(response["mediaId"])
                let isImagePath = path == "media/" + mediaID && mediaID.range(of: "^[1-9][0-9]{15}$", options: .regularExpression) != nil
                if isImagePath, let cached = lastImage, cached.id == mediaID { return cached.data }
                let cacheTicket = cacheGeneration
                var resource = "media/" + mediaID
                if path.hasPrefix(resource + "/items/") {
                    guard let slot = path.split(separator: "/").last, let index = Int(slot),
                          (0...8).contains(index), path == resource + "/items/" + String(index) else { throw malformed }
                    resource = "gallery/" + mediaID + "/" + String(index)
                }
                let data = try await transfer(resource)
                guard let encoded = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String,
                      let binary = Data(base64Encoded: encoded), binary.count <= 524_288 else { throw malformed }
                if cacheTicket == cacheGeneration, isImagePath, binary.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                   let source = CGImageSourceCreateWithData(binary as CFData, nil),
                   CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == 1 {
                    lastImage = ApprovedImage(id: mediaID, encoded: encoded, data: binary)
                }
                return binary
            }
            if login {
                result["token"] = account.refresh
                result.removeValue(forKey: "recoveryCode")
            }
            return try JSONSerialization.data(withJSONObject: result)
        } catch {
            if login && ticket == generation {
                signOut()
                // Firebase Auth and the first profile write are separate. Never ask
                // the person to create a second account when their email is registered.
                if path == "auth/register", let failure = error as? ServiceError,
                   failure.error == "nickname_taken" || failure.error == "invalid_nickname" {
                    throw Issue(message: "邮箱已注册成功，但昵称不可用。请用此邮箱登录，再到个人资料中修改昵称。")
                }
            }
            throw error
        }
    }
}
#endif

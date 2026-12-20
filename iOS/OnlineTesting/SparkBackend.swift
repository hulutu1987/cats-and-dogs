#if CATS_DOGS_ONLINE_TESTING
import Combine
import Foundation
import Security

private struct SparkConfig: Decodable {
    let projectId: String
    let apiKey: String
}

struct SparkIdentity: Codable {
    let uid, email, refreshToken: String
}

struct SparkEntry: Identifiable, Hashable {
    let path, author, text, timestamp: String
    let deviceModel, locationCity: String?
    var id: String { path }
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp)
    }
}

private struct SparkFailure: LocalizedError {
    let status: Int
    let code: String
    var expired: Bool {
        ["TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND", "INVALID_REFRESH_TOKEN", "INVALID_GRANT"].contains(code)
    }
    var errorDescription: String? {
        switch code {
        case "EMAIL_EXISTS": return "这个邮箱已注册，可直接登录。"
        case "INVALID_EMAIL": return "请填写有效的邮箱地址。"
        case "WEAK_PASSWORD": return "请使用至少 6 位的密码。"
        case "INVALID_LOGIN_CREDENTIALS", "INVALID_PASSWORD", "EMAIL_NOT_FOUND": return "邮箱或密码不正确。"
        case "TOO_MANY_ATTEMPTS_TRY_LATER", "RESOURCE_EXHAUSTED": return "请求较多，请稍后再试。"
        case "PERMISSION_DENIED": return "当前账号没有访问这项内容的权限。"
        case "NOT_FOUND": return "这条内容已不存在。"
        case "UNAVAILABLE": return "线上服务暂时不可用，请稍后重试。"
        default: return expired ? "登录已过期，请重新登录。" : "线上请求未完成（\(status)），请重试。"
        }
    }
}

private enum SparkCredentials {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.example.catsdogs.staging.firebase",
         kSecAttrAccount as String: "catsdogs-text-example"]
    }
    static func load() throws -> SparkIdentity? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw Issue(message: "无法读取安全登录信息，请先解锁设备再重试。")
        }
        return try JSONDecoder().decode(SparkIdentity.self, from: data)
    }
    static func save(_ identity: SparkIdentity) throws {
        let data = try JSONEncoder().encode(identity)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var record = query
            record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            record[kSecValueData as String] = data
            status = SecItemAdd(record as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Issue(message: "无法安全保存登录信息，请重试。") }
    }
    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Issue(message: "退出未完成，请解锁设备后重试。") }
    }
}

@MainActor final class SparkBackend: ObservableObject {
    @Published private(set) var identity: SparkIdentity?
    @Published private(set) var starting = true
    @Published private(set) var startupError = ""
    private var config: SparkConfig?
    private var bearer = ""
    private var expires = Date.distantPast
    private var epoch = UUID()
    private var refreshing: Task<String, Error>?
    private let http: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 18
        return URLSession(configuration: configuration)
    }()

    func open() {
        starting = true
        defer { starting = false }
        do {
            guard let file = Bundle.main.url(forResource: "SparkClient", withExtension: "json") else {
                throw Issue(message: "此安装包缺少线上测试配置，请重新安装。")
            }
            config = try JSONDecoder().decode(SparkConfig.self, from: Data(contentsOf: file))
            identity = try SparkCredentials.load()
            startupError = ""
        } catch { startupError = error.localizedDescription }
    }

    private func json(_ request: URLRequest) async throws -> Any {
        let (data, response) = try await http.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Issue(message: "未能连接线上服务。") }
        if !(200..<300).contains(status) {
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let error = body?["error"] as? [String: Any]
            let reason = ((error?["message"] as? String ?? "").components(separatedBy: " : ").first) ?? ""
            let code = reason.range(of: "^[A-Z_]+$", options: .regularExpression) != nil ? reason : error?["status"] as? String ?? ""
            throw SparkFailure(status: status, code: code)
        }
        return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data)
    }

    private func authRequest(_ host: String, _ action: String) throws -> URLRequest {
        guard let config else { throw Issue(message: "缺少线上测试配置。") }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = host; parts.path = "/v1/" + action
        parts.queryItems = [URLQueryItem(name: "key", value: config.apiKey)]
        guard let url = parts.url else { throw Issue(message: "账号服务地址配置有误。") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return request
    }

    func signIn(email: String, password: String, register: Bool) async throws {
        var req = try authRequest("identitytoolkit.googleapis.com", register ? "accounts:signUp" : "accounts:signInWithPassword")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": password, "returnSecureToken": true])
        let ticket = epoch
        guard let values = try await json(req) as? [String: Any],
              let uid = values["localId"] as? String, let refresh = values["refreshToken"] as? String,
              let token = values["idToken"] as? String, ticket == epoch else { throw Issue(message: "无法确认登录，请重试。") }
        let account = SparkIdentity(uid: uid, email: values["email"] as? String ?? email, refreshToken: refresh)
        try SparkCredentials.save(account)
        bearer = token
        expires = Date().addingTimeInterval(Double(values["expiresIn"] as? String ?? "") ?? 3600)
        identity = account; epoch = UUID()
    }

    func signOut() throws {
        try SparkCredentials.clear()
        epoch = UUID(); refreshing?.cancel(); refreshing = nil
        bearer = ""; expires = .distantPast; identity = nil
    }

    private func token() async throws -> String {
        guard let account = identity else { throw Issue(message: "请登录后继续。") }
        if expires.timeIntervalSinceNow > 45, !bearer.isEmpty { return bearer }
        if let refreshing { return try await refreshing.value }
        let ticket = epoch
        let refresh = Task { @MainActor in
            var req = try authRequest("securetoken.googleapis.com", "token")
            var body = URLComponents()
            body.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token"), URLQueryItem(name: "refresh_token", value: account.refreshToken)]
            req.httpBody = body.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            guard let values = try await json(req) as? [String: Any], let next = values["id_token"] as? String,
                  let renewed = values["refresh_token"] as? String, values["user_id"] as? String == account.uid else {
                throw Issue(message: "无法恢复登录，请重试。")
            }
            guard ticket == epoch else { throw CancellationError() }
            let account = SparkIdentity(uid: account.uid, email: account.email, refreshToken: renewed)
            try SparkCredentials.save(account)
            identity = account; bearer = next
            expires = Date().addingTimeInterval(Double(values["expires_in"] as? String ?? "") ?? 3600)
            return next
        }
        refreshing = refresh
        defer { if ticket == epoch { refreshing = nil } }
        do { return try await refresh.value }
        catch let e as SparkFailure where e.expired {
            if ticket == epoch { try signOut() }
            throw e
        }
    }

    private var documentRoot: String { "projects/catsdogs-text-example/databases/(default)/documents" }

    private func firestore(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any {
        guard config?.projectId == "catsdogs-text-example", let url = URL(string: "https://firestore.googleapis.com/v1/" + documentRoot + path) else {
            throw Issue(message: "数据库配置有误。")
        }
        let ticket = epoch
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        func send() async throws -> Any {
            let current = try await token()
            guard ticket == epoch else { throw CancellationError() }
            request.setValue("Bearer " + current, forHTTPHeaderField: "Authorization")
            let value = try await json(request)
            guard ticket == epoch else { throw CancellationError() }
            return value
        }
        do { return try await send() }
        catch let error as SparkFailure where error.status == 401 && ticket == epoch {
            expires = .distantPast
            return try await send()
        }
    }

    private func entry(_ document: [String: Any]) throws -> SparkEntry {
        guard let name = document["name"] as? String, name.hasPrefix(documentRoot + "/"),
              let fields = document["fields"] as? [String: [String: String]],
              let author = fields["authorId"]?["stringValue"], let text = fields["text"]?["stringValue"],
              let timestamp = fields["createdAt"]?["timestampValue"] else { throw Issue(message: "帖子格式有误，请刷新。") }
        return SparkEntry(path: String(name.dropFirst(documentRoot.count)), author: author, text: text, timestamp: timestamp,
                          deviceModel: fields["deviceModel"]?["stringValue"], locationCity: fields["locationCity"]?["stringValue"])
    }

    func entries(post: SparkEntry? = nil, after: SparkEntry? = nil) async throws -> [SparkEntry] {
        var query: [String: Any] = ["from": [["collectionId": post == nil ? "posts" : "comments"]],
            "orderBy": [["field": ["fieldPath":"createdAt"],"direction":"DESCENDING"],["field":["fieldPath":"__name__"],"direction":"DESCENDING"]], "limit": 20]
        if let after {
            query["startAt"] = ["values": [["timestampValue": after.timestamp], ["referenceValue": documentRoot + after.path]], "before": false]
        }
        let rows = try await firestore((post?.path ?? "") + ":runQuery", method: "POST", body: ["structuredQuery": query]) as? [[String: Any]] ?? []
        return try rows.compactMap { row in try (row["document"] as? [String: Any]).map(entry) }
    }

    func publish(text: String, id: UUID, post: SparkEntry? = nil, city: String? = nil) async throws {
        guard let uid = identity?.uid else { throw Issue(message: "请登录后发表。") }
        let path = (post?.path ?? "") + (post == nil ? "/posts/" : "/comments/") + id.uuidString.lowercased()
        var fields = ["text": ["stringValue": text], "authorId": ["stringValue": uid]]
        if post == nil {
            fields["deviceModel"] = ["stringValue": PostingDevice.model]
            if let city { fields["locationCity"] = ["stringValue": city] }
        }
        let write: [String: Any] = ["update": ["name": documentRoot + path, "fields": fields],
            "updateTransforms": [["fieldPath": "createdAt", "setToServerValue": "REQUEST_TIME"]], "currentDocument": ["exists":false]]
        do { _ = try await firestore(":commit", method: "POST", body: ["writes": [write]]) }
        catch let error as SparkFailure where error.status == 409 || error.code == "FAILED_PRECONDITION" {
            guard let prior = try await firestore(path) as? [String: Any] else { throw error }
            let saved = try entry(prior)
            guard saved.author == uid, saved.text == text, saved.deviceModel == fields["deviceModel"]?["stringValue"], saved.locationCity == fields["locationCity"]?["stringValue"] else { throw error }
        }
    }

    func vote(on post: SparkEntry, set value: Int? = nil) async throws -> Int {
        guard let uid = identity?.uid else { throw Issue(message: "请登录后继续。") }
        let path = post.path + "/votes/" + uid
        if let value {
            if value == 0 { _ = try await firestore(path, method: "DELETE") }
            else { _ = try await firestore(path, method: "PATCH", body: ["fields": ["value": ["integerValue": String(value)]]]) }
            return value
        }
        do {
            let doc = try await firestore(path) as? [String: Any]
            let fields = doc?["fields"] as? [String: [String: String]]
            return Int(fields?["value"]?["integerValue"] ?? "") ?? 0
        } catch let e as SparkFailure where e.status == 404 { return 0 }
    }
}
#endif

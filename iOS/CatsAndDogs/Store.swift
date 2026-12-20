import CryptoKit
import ImageIO
import OSLog
import SwiftUI
import UserNotifications

struct LanguagePreferences: Codable {
  var enabled = true
  var writing = true
  var translation = true
  var speech = true
  var automatic = true
  var originalLanguages: Set<String> = []
  var editorTarget: String = "en"
  var useWriting: Bool { enabled && writing }
  var useTranslation: Bool { enabled && translation }
  var useSpeech: Bool { enabled && speech }
  private enum CodingKeys: String, CodingKey { case enabled, writing, translation, speech, automatic, originalLanguages, editorTarget }
  init() {}
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    writing = try values.decodeIfPresent(Bool.self, forKey: .writing) ?? true
    translation = try values.decodeIfPresent(Bool.self, forKey: .translation) ?? true
    speech = try values.decodeIfPresent(Bool.self, forKey: .speech) ?? true
    automatic = try values.decodeIfPresent(Bool.self, forKey: .automatic) ?? true
    originalLanguages = try values.decodeIfPresent(Set<String>.self, forKey: .originalLanguages) ?? []
    editorTarget = try values.decodeIfPresent(String.self, forKey: .editorTarget) ?? "en"
  }
}
struct PostDraft: Codable {
  var text = ""
  var image, video: Data?
  var visibility = "public"
  var requestID = UUID().uuidString
  mutating func edited() { requestID = UUID().uuidString }
}
enum MainTab: Hashable, CaseIterable {
  case feed, trends, me, editor
  var title: String {
    switch self { case .feed: "首页"; case .trends: "热榜"; case .me: "我"; case .editor: "编辑" }
  }
  var symbol: String {
    switch self { case .feed: "house"; case .trends: "chart.line.uptrend.xyaxis"; case .me: "person"; case .editor: "square.and.pencil" }
  }
}

enum Destination: Hashable {
  case search
  case post(String, String?)
  case discussion(String)
  case author(String, String?)
  case connections(ConnectionList)
  case sharedProfile(String)
  case profileSharing
  case settings, aiSettings, notices, myPosts, blocks, support, account, profile, publicSelf
}
// The wait bounds a quiet HTTP connection, not the delivery time of a change.
struct RevisionWait {
  static let seconds = 8
  static func query(after revision: Int) -> [URLQueryItem] {
    [.init(name: "since", value: String(revision)), .init(name: "wait", value: String(seconds))]
  }
  static func fallback(for status: Int?) -> Duration? {
    switch status {
    case 400, 404, 405, 422, 501: return .seconds(60)
    case 429, 503: return .seconds(10)
    default: return nil
    }
  }
  static func heartbeatDelay(elapsed: Duration) -> Duration {
    // Throttle servers that ignore the wait query. A real heartbeat reconnects immediately.
    max(.zero, .milliseconds(600) - elapsed)
  }
  static func retryDelay(attempt: Int) -> Duration {
    .milliseconds(250 << min(5, max(0, attempt)))
  }
  static func retryStartup(_ error: Error, attempt: Int) -> Bool {
    guard attempt < 2, let failure = error as? URLError else { return false }
    switch failure.code {
    case .networkConnectionLost, .timedOut, .notConnectedToInternet,
         .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return true
    default: return false
    }
  }
}

@MainActor final class Store: ObservableObject {
  let api = Service()
  private let metrics = Logger(subsystem: Bundle.main.bundleIdentifier ?? "catsdogs", category: "performance")
  @Published private(set) var me: Person?
  @Published var languagePreferences = LanguagePreferences() {
    didSet {
      if let key = languageKey, let data = try? JSONEncoder().encode(languagePreferences) {
        UserDefaults.standard.set(data, forKey: key)
      }
    }
  }
  private var languageKey: String? {
    guard let id = me?.id else { return nil }
    let digest = SHA256.hash(data: Data((api.localNamespace + "|" + id).utf8)).map {
      String(format: "%02x", $0)
    }.joined()
    return "catsdogs.language." + digest
  }
  private func loadLanguagePreferences() {
    let stored = languageKey.flatMap { UserDefaults.standard.data(forKey: $0) }.flatMap {
      try? JSONDecoder().decode(LanguagePreferences.self, from: $0)
    }
    languagePreferences = stored ?? LanguagePreferences()
  }
  func clearLanguagePreferences() {
    if let key = languageKey { UserDefaults.standard.removeObject(forKey: key) }
  }
  @Published var posts: [Post] = []
  @Published var nextCursor: String?
  @Published private(set) var homeUpdates = [HomeUpdate]()
  private var homeInbox = HomeUpdateInbox()
  #if DEBUG && targetEnvironment(simulator)
  @Published private(set) var completedPulls = 0
  #endif

  private func applyHomeUpdates(_ page: Page<Post>) {
    guard topic == nil, let owner = me?.id else { return }
    guard let candidates = page.homeUpdates else {
      homeUpdates = []
      return
    }
    homeInbox.bind(namespace: api.localNamespace, account: owner)
    let newest = page.items.map { HomePosition(time: $0.createdAt, id: $0.id) }.max()
    let result = homeInbox.accept(newest: newest, candidates: candidates)
    if result != homeUpdates { homeUpdates = result }
  }

  func openedHomePost(_ post: Post) {
    guard let owner = me?.id, !suspended else { return }
    homeInbox.bind(namespace: api.localNamespace, account: owner)
    homeInbox.opened(HomePosition(time: post.createdAt, id: post.id))
    if homeUpdates.contains(where: { $0.id == post.id }) {
      homeUpdates.removeAll { $0.id == post.id }
    }
  }

  func openHomeUpdate(_ batch: [String]) async {
    guard let token = api.token, remoteContentReady, tab == .feed, topic == nil, feedPath.isEmpty,
          let first = batch.first, homeUpdates.contains(where: { $0.id == first }) else { return }
    let scope = feedScope
    await refresh(force: true)
    guard !Task.isCancelled, remoteContentReady, api.token == token, scope == feedScope,
          tab == .feed, topic == nil, feedPath.isEmpty, feedError.isEmpty else { return }
    // A later post may arrive during refresh. Only acknowledge the tapped batch,
    // and re-check visibility before navigating. Opening a detail directly still
    // consumes just that post and does not mark other posts as read.
    let ids = Set(batch)
    guard let target = homeUpdates.first(where: { ids.contains($0.id) }) else { return }
    homeInbox.dismiss(ids)
    homeUpdates.removeAll { ids.contains($0.id) }
    if posts.contains(where: { $0.id == target.id }) { anchor = target.id }
    navigate(.post(target.id, nil))
  }

  func pullHomeFeed() async {
    guard let token = api.token, !suspended, tab == .feed, feedPath.isEmpty else { return }
    let scope = feedScope
    // SwiftUI may replace the refresh action during a live update. The store
    // owns the read until it commits or the account, topic or scene changes.
    await Task { @MainActor in
      guard api.token == token, feedScope == scope, tab == .feed, feedPath.isEmpty else { return }
      await readFeed(force: true, pulled: true)
    }.value
  }

  func eraseHomeUpdates() {
    guard let owner = me?.id else { return }
    homeInbox.bind(namespace: api.localNamespace, account: owner)
    homeInbox.erase()
    homeUpdates = []
  }

  @Published private(set) var topic: String?
  @Published private(set) var changingTopic = false
  private var feedScope = UUID()
  private var feedTicket = UUID()
  private var validationID = UUID()
  @Published private(set) var suspended = false
  var remoteContentReady: Bool { !suspended && !rechecking && authorizationError.isEmpty }
  private var resumeTab: MainTab?
  @Published var feedError = ""
  @Published var starting = true
  @Published var bootError = ""
  @Published var rechecking = false
  @Published var authorizationError = ""
  @Published var recovery = ""
  @Published var timelineReport: ReportTarget?
  @Published var repostPrompt: Post?
  @Published private(set) var sentReposts = Set<String>()
  @Published private(set) var submittingReposts = Set<String>()
  @Published var tab: MainTab = .feed
  @Published var feedPath = [Destination]()
  @Published var trendsPath = [Destination]()
  @Published var mePath = [Destination]()
  @Published var editorPath = [Destination]()
  let editor = EditorDraftLibrary()
  private var legacyDraft = PostDraft()
  private var commentDrafts: [String: CommentDraft] = [:]
  private let vault = DraftVault()
  private var saveTask: Task<Void, Never>?
  @Published var anchor: String?
  // A reaction receipt can advance the live cursor on its own screen, but cannot
  // authorize cached data when navigating, paging, or returning to the app.
  private var reactionRevision: Int?
  @Published var revision: Int? { didSet { reactionRevision = nil } }

  func acceptReaction(base: Int?, result: Int?) {
    guard let base, let result, result >= base, base == (reactionRevision ?? revision) else { return }
    reactionRevision = result
  }
  @Published var changeCount = 0
  @Published var connectionUpdate = UUID()
  @Published private(set) var trendAccess: String?
  var trendScope: String {
    let viewer = me?.id ?? ""
    return viewer + ":" + (trendAccess ?? "rev-\(changeCount)")
  }
  private var boardMedia: (scope: String, paths: Set<String>)?
  func authorizeCovers(_ rows: [RankedPost], scope: String) {
    guard scope == trendScope, trendAccess != nil else { return }
    boardMedia = (scope, Set(rows.compactMap(\.coverPath)))
  }
  private var pendingLink: Destination?
  private var readDay = -1
  private var submittedReads = Set<String>()
  private var inFlightReads = Set<String>()
  var visibleRoute: Destination? {
    switch tab {
    case .feed: return feedPath.last
    case .trends: return trendsPath.last
    case .me: return mePath.last
    case .editor: return editorPath.last
    }
  }
  private var feedTask: Task<Void, Never>?
  private var readingMore = false
  private let images = NSCache<NSString, UIImage>()
  private var cachedPaths = Set<String>()
  private var downloads = [String: (id: UUID, task: Task<UIImage, Error>)]()

  init() {
    LocalMedia.clearPreviousPlayback()
    api.activityChanged = { [weak self] in
      self?.affinityPending = true
      self?.refreshAffinityIfNeeded()
    }
    api.expired = { [weak self] in
      guard let self else { return }
      let link = starting ? pendingLink : nil
      clear(eraseEditor: false)
      pendingLink = link
    }
    images.totalCostLimit = 32 * 1024 * 1024
  }
  func start() async {
    starting = true
    bootError = ""
    api.token = api.restoreToken()
    if let session = api.token {
      do {
        var attempt = 0
        while true {
          do {
            let account: Person = try await api.call("me")
            try Task.checkCancellation()
            guard api.token == session else { throw CancellationError() }
            me = account
            break
          } catch {
            guard api.token == session, RevisionWait.retryStartup(error, attempt: attempt),
              UIApplication.shared.applicationState != .background else { throw error }
            try await Task.sleep(for: RevisionWait.retryDelay(attempt: attempt))
            guard api.token == session, UIApplication.shared.applicationState != .background else { throw error }
            attempt += 1
          }
        }
        loadLanguagePreferences()
        if let token = api.token {
          let restored = vault.read(token: token)
          if let user = me?.id {
            editor.bind(namespace: api.localNamespace, user: user)
            if !editor.migrate(restored.post) { legacyDraft = restored.post }
          }
          commentDrafts = restored.comments
          flushDrafts()
        }
        await refresh(force: true)
      } catch { if api.token == session { bootError = userMessage(error) } }
    }
    starting = false
    consumeLink()
  }
  func enter(_ result: AuthResult) async {
    let deepLink = pendingLink
    clear()
    pendingLink = deepLink
    api.saveToken(result.token)
    me = result.user
    editor.bind(namespace: api.localNamespace, user: result.user.id)
    loadLanguagePreferences()
    recovery = result.recoveryCode ?? ""
    await refresh(force: true)
    consumeLink()
  }
  private var profileTicket = UUID()
  private var affinityTask: Task<Void, Never>?
  private var affinityPending = false
  private var affinityRevision: Int?

  // Group concurrent read receipts and fast reactions. A write that finishes
  // during a read needs one more pass before its result can be displayed.
  // On the public build /me is projected locally from the authorized journal.
  private func refreshAffinityIfNeeded() {
    guard affinityPending, affinityTask == nil, remoteContentReady,
          let owner = me?.id, let session = api.token else { return }
    affinityTask = Task { @MainActor [weak self] in
      defer { if !Task.isCancelled { self?.affinityTask = nil } }
      while true {
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        guard let self, affinityPending, remoteContentReady,
              api.token == session, me?.id == owner, !Task.isCancelled else { return }
        affinityPending = false
        do {
          let snapshot: Person = try await api.call("me")
          guard api.token == session, me?.id == owner, !Task.isCancelled else { return }
          guard remoteContentReady else { affinityPending = true; return }
          if affinityPending { continue }
          if var person = me, person.updateAffinity(from: snapshot) {
            affinityRevision = snapshot.revision
            me = person
          }
        } catch {
          // Preserve the last good value and retry on a verified feed or the
          // next action. A failed decoration must not fail the original write.
          if !Task.isCancelled, api.token == session, me?.id == owner { affinityPending = true }
        }
        return
      }
    }
  }

  func acceptProfile(_ profile: Person) {
    guard profile.id == me?.id else { return }
    profileTicket = UUID()
    var incoming = profile
    if let affinityRevision, let version = profile.revision, version < affinityRevision {
      incoming.petAffinity = me?.petAffinity
    } else {
      affinityRevision = profile.revision
    }
    me = incoming
  }
  func reloadMe() async throws {
    guard let session = api.token else { return }
    let ticket = UUID()
    profileTicket = ticket
    let profile: Person = try await api.call("me")
    guard api.token == session, ticket == profileTicket, !Task.isCancelled else { return }
    acceptProfile(profile)
  }
  func clear(eraseEditor: Bool = true) {
    affinityTask?.cancel()
    affinityTask = nil
    affinityPending = false
    affinityRevision = nil
    suspended = false
    resumeTab = nil
    validationID = UUID()
    editor.unbind(erase: eraseEditor)
    homeUpdates = []
    homeInbox = HomeUpdateInbox()
    saveTask?.cancel()
    pendingLink = nil
    readDay = -1
    submittedReads.removeAll()
    inFlightReads.removeAll()
    if let token = api.token { vault.erase(token: token) }
    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    api.saveToken(nil)
    commentDrafts.removeAll()
    topic = nil
    changingTopic = false
    feedScope = UUID()
    feedTask?.cancel()
    feedTask = nil
    me = nil
    trendAccess = nil
    languagePreferences = LanguagePreferences()
    purge()
    timelineReport = nil
    repostPrompt = nil
    sentReposts.removeAll()
    submittingReposts.removeAll()
    feedPath = []
    trendsPath = []
    mePath = []
    editorPath = []
    posts = []
    nextCursor = nil
    legacyDraft = PostDraft()
    anchor = nil
    revision = nil
    recovery = ""
    tab = .feed
    bootError = ""
    rechecking = false
    authorizationError = ""
    feedError = ""
    changeCount += 1
  }
  func selectTopic(_ value: String?) {
    tab = .feed
    feedPath = []
    trendsPath = []
    feedTask?.cancel()
    feedTask = nil
    feedScope = UUID()
    topic = value
    homeUpdates = []
    anchor = nil
    posts = []
    nextCursor = nil
    revision = nil
    readingMore = false
    feedError = ""
    let scope = feedScope
    changingTopic = true
    Task {
      await refresh()
      if scope == feedScope { changingTopic = false }
    }
  }

  private var scopeParameters: [URLQueryItem] {
    topic.map { [URLQueryItem(name: "topic", value: $0)] } ?? []
  }

  var liveRevision: Int? {
    guard tab == .feed, let reactionRevision else { return revision }
    switch visibleRoute {
    case nil, .post, .discussion: return reactionRevision
    default: return revision
    }
  }

  // A separate cancellable reader keeps tab changes, media and writes independent of the wait.
  // Only a committed feed read (or a contiguous own reaction receipt) advances our cursor.
  func followChanges() async {
    guard let owner = api.token else { return }
    let clock = ContinuousClock()
    var usePlainGETUntil = clock.now
    var failures = 0
    while !Task.isCancelled, api.token == owner, me != nil {
      if suspended || rechecking || feedTask != nil {
        do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
        continue
      }
      let scope = feedScope, generation = changeCount, observedTicket = feedTicket
      var requestedPage = false
      let started = clock.now
      do {
        if authorizationError.isEmpty, let since = liveRevision, since >= 0 {
          let answer: Revision
          if clock.now < usePlainGETUntil {
            answer = try await api.call("revision")
          } else {
            do {
              answer = try await api.nextRevision(after: since)
            } catch let failure as ServiceError {
              guard let delay = RevisionWait.fallback(for: failure.httpStatus) else { throw failure }
              usePlainGETUntil = clock.now.advanced(by: delay)
              try Task.checkCancellation()
              guard api.token == owner else { return }
              answer = try await api.call("revision")
            }
          }
          try Task.checkCancellation()
          guard api.token == owner else { return }
          guard scope == feedScope, generation == changeCount, observedTicket == feedTicket,
            !rechecking, !suspended else { continue }
          if answer.revision == liveRevision {
            if answer.trendAccess != trendAccess { trendAccess = answer.trendAccess }
            failures = 0
            if answer.revision == since {
              let rest = RevisionWait.heartbeatDelay(elapsed: started.duration(to: clock.now))
              if rest > .zero { try await Task.sleep(for: rest) }
            }
            continue
          }
        }
        // Never publish a remote revision before its corresponding feed is available.
        requestedPage = true
        await refresh(force: true)
        try Task.checkCancellation()
        guard owner == api.token else { return }
        guard scope == feedScope else { continue }
        if !feedError.isEmpty || revision == nil {
          throw Issue(message: feedError)
        }
        failures = 0
      } catch {
        guard !Task.isCancelled, api.token == owner else { return }
        guard scope == feedScope, !rechecking, !suspended else { continue }
        // A completed read may have revalidated the same revision while the
        // old listener was in flight. Its failure must not invalidate that read.
        if !requestedPage {
          guard generation == changeCount, observedTicket == feedTicket, feedTask == nil else { continue }
          hideUnverifiedContent()
          feedError = userMessage(error)
        }
        do { try await Task.sleep(for: RevisionWait.retryDelay(attempt: failures)) }
        catch { return }
        failures = min(failures + 1, 5)
      }
    }
  }

  func refresh(force: Bool = false) async {
    await readFeed(force: force, pulled: false)
  }

  private func readFeed(force: Bool, pulled: Bool) async {
    guard !suspended, let session = api.token else { return }
    let scope = feedScope
    // Multiple callers can wake together after a live read. Queue them
    // behind the new owner instead of replacing that owner's ticket.
    while let task = feedTask {
      let waiting = feedTicket
      await task.value
      if feedTicket == waiting { feedTask = nil }
      if !force || suspended || api.token != session || scope != feedScope || Task.isCancelled { return }
    }
    let ticket = UUID()
    feedTicket = ticket
    let task = Task { @MainActor in
      do {
        if !force, let revision {
          metrics.debug("feed_revision_check")
          let result: Revision = try await api.call("revision")
          guard api.token == session, feedTicket == ticket, scope == feedScope, !Task.isCancelled else { return }
          if result.trendAccess != trendAccess { trendAccess = result.trendAccess }
          if result.revision == revision {
            finishFeedValidation()
            return
          }
        }
        metrics.debug("feed_page_read")
        let result: Page<Post> = try await api.call("posts", query: scopeParameters)
        guard api.token == session, feedTicket == ticket, scope == feedScope, !Task.isCancelled else { return }
        if result.trendAccess != trendAccess { trendAccess = result.trendAccess }
        if revision != result.revision {
          let authorized = Set(result.items.flatMap { post in
            [post.imagePath, post.thumbnailPath, post.videoPath].compactMap { $0 } +
              post.displayMedia.flatMap { [$0.path, $0.thumbnailPath].compactMap { $0 } }
          })
          let covers = boardMedia.flatMap { $0.scope == trendScope ? $0.paths : nil } ?? []
          purge(keeping: authorized.union(covers))
          changeCount += 1
        }
        applyHomeUpdates(result)
        posts = result.items
        nextCursor = result.nextCursor
        revision = result.revision
        finishFeedValidation()
        if pulled {
          metrics.debug("home_pull_committed")
          #if DEBUG && targetEnvironment(simulator)
          completedPulls += 1
          #endif
        }
      } catch {
        guard api.token == session, feedTicket == ticket, scope == feedScope, !Task.isCancelled else { return }
        hideUnverifiedContent()
        feedError = userMessage(error)
      }
    }
    feedTask = task
    await task.value
    if feedTicket == ticket { feedTask = nil }
  }
  private func finishFeedValidation() {
    feedError = ""
    if !authorizationError.isEmpty { authorizationError = "" }
    refreshAffinityIfNeeded()
  }
  func loadMore() async {
    guard !readingMore, let cursor = nextCursor else { return }
    let scope = feedScope
    readingMore = true
    defer { if scope == feedScope { readingMore = false } }
    do {
      let page: Page<Post> = try await api.call(
        "posts", query: scopeParameters + [.init(name: "cursor", value: cursor)])
      guard scope == feedScope, cursor == nextCursor else { return }
      guard page.revision == revision else {
        await refresh(force: true)
        return
      }
      let ids = Set(posts.map(\.id))
      posts.append(contentsOf: page.items.filter { !ids.contains($0.id) })
      nextCursor = page.nextCursor
    } catch { if scope == feedScope { feedError = userMessage(error) } }
  }
  func revalidate() async {
    guard !suspended, let owner = me?.id else { return }
    let ticket = UUID()
    validationID = ticket
    rechecking = true
    await refresh()
    guard ticket == validationID, me?.id == owner, !suspended else { return }
    authorizationError = feedError
    rechecking = false
    refreshAffinityIfNeeded()
  }

  func conceal() {
    guard me != nil else { return }
    // An interrupted foreground transition can resume a connection without
    // ever reaching .active. Pause that connection on every return to background.
    api.pauseRealtime()
    guard !suspended else { return }
    suspended = true
    affinityTask?.cancel()
    affinityTask = nil
    affinityPending = true
    resumeTab = tab
    validationID = UUID()
    rechecking = true
    // Don't let an old in-flight read block or unmask a new foreground session.
    feedTicket = UUID()
    feedTask?.cancel()
    feedTask = nil
    flushDrafts()
  }

  func prepareForeground() {
    if suspended { api.resumeRealtime() }
  }

  func enterForeground() {
    if suspended {
      api.resumeRealtime()
      if let resumeTab, tab != resumeTab { tab = resumeTab }
      self.resumeTab = nil
      suspended = false
    }
    guard rechecking, me != nil else { return }
    Task { await revalidate() }
  }
  private func scheduleDraftSave() {
    saveTask?.cancel()
    guard api.token != nil else { return }
    saveTask = Task {
      do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
      flushDrafts()
    }
  }
  func flushDrafts() {
    guard let token = api.token else { return }
    vault.save(Drafts(post: legacyDraft, comments: commentDrafts), token: token)
  }
  func commentDraft(_ post: String) -> CommentDraft { commentDrafts[post] ?? CommentDraft() }
  func saveCommentDraft(_ value: CommentDraft, for post: String) {
    if value.text.isEmpty && value.audio == nil && value.parentID == nil {
      commentDrafts[post] = nil
    } else {
      commentDrafts[post] = value
    }
    scheduleDraftSave()
  }
  private func hideUnverifiedContent() {
    homeUpdates = []
    trendAccess = nil
    posts = []
    revision = nil
    nextCursor = nil
    purge()
    changeCount += 1
  }
  // Count live entries only; NSCache may have evicted a bitmap under memory pressure.
  var cacheBytes: Int {
    let cache = URLCache.shared
    return cachedPaths.reduce(cache.currentDiskUsage + cache.currentMemoryUsage + api.cachedBytes) { total, path in
      guard let bitmap = images.object(forKey: path as NSString)?.cgImage else { return total }
      return total + bitmap.bytesPerRow * bitmap.height
    }
  }
  func clearCache() {
    // Never sweep temporary files or Application Support. They may hold an active
    // voice recording, a draft attachment or a submission awaiting confirmation.
    purge()
    api.clearMediaCache()
    URLCache.shared.removeAllCachedResponses()
  }
  func purge(keeping authorized: Set<String> = []) {
    if authorized.isEmpty {
      boardMedia = nil
      images.removeAllObjects()
      AvatarImages.clearCache()
      cachedPaths.removeAll()
    } else {
      for path in cachedPaths.subtracting(authorized) {
        images.removeObject(forKey: path as NSString)
      }
      cachedPaths.formIntersection(authorized)
    }
    // Preserve only immutable media paths re-authorized by this feed revision.
    for path in Set(downloads.keys).subtracting(authorized) {
      downloads.removeValue(forKey: path)?.task.cancel()
    }
  }
  func cachedImage(_ path: String) -> UIImage? {
    images.object(forKey: path as NSString)
  }
  func image(_ path: String) async throws -> UIImage {
    if let image = cachedImage(path) { return image }
    if let existing = downloads[path] { return try await existing.task.value }
    let generation = UUID()
    let task = Task { () throws -> UIImage in
      metrics.debug("media_physical_read")
      let data = try await api.bytes(path: path)
      let decoded = try await Task.detached(priority: .utility) {
        try decodeImage(data, maximum: 1300)
      }.value
      try Task.checkCancellation()
      guard downloads[path]?.id == generation else { throw CancellationError() }
      cachedPaths.insert(path)
      images.setObject(
        decoded, forKey: path as NSString, cost: Int(decoded.size.width * decoded.size.height * 4))
      return decoded
    }
    downloads[path] = (generation, task)
    defer { if downloads[path]?.id == generation { downloads.removeValue(forKey: path) } }
    return try await task.value
  }
  func repost(_ subject: Post, city: String?, commentary: String = "") async throws {
    guard let session = api.token, subject.allowsRepost,
      submittingReposts.insert(subject.id).inserted
    else { throw CancellationError() }
    defer { if api.token == session { submittingReposts.remove(subject.id) } }
    let attempt = try editor.beginRepost(subject.id, city: city, commentary: commentary)
    do {
      var body: [String: Any] = ["requestId": attempt.requestID]
      if let text = attempt.commentary { body["text"] = text }
      if let model = attempt.deviceModel { body["deviceModel"] = model }
      if let city = attempt.locationCity { body["locationCity"] = city }
      let _: Post = try await api.call("posts/" + subject.id + "/repost", "POST", body)
      guard api.token == session else { return }
      editor.endRepost(subject.id)
      sentReposts.insert(subject.id)
      await refresh(force: true)
    } catch {
      if let issue = error as? ServiceError, issue.definitivelyRejected { editor.endRepost(subject.id) }
      throw error
    }
  }
  func applyPostUpdate(_ updated: Post) {
    guard let index = posts.firstIndex(where: { $0.id == updated.id }) else { return }
    posts[index] = updated
  }
  func navigate(_ destination: Destination) {
    switch tab {
    case .feed: feedPath.append(destination)
    case .trends: trendsPath.append(destination)
    case .me: mePath.append(destination)
    case .editor: editorPath.append(destination)
    }
  }
  func home() {
    tab = .feed
    feedPath = []
    trendsPath = []
    mePath = []
    editorPath = []
  }
  func recordRead(post: String) async {
    guard let token = api.token, me != nil, !rechecking, !Task.isCancelled else { return }
    let day = Int(Date().timeIntervalSince1970 / 86400)
    if readDay != day {
      readDay = day
      submittedReads.removeAll()
      inFlightReads.removeAll()
    }
    guard !submittedReads.contains(post), inFlightReads.insert(post).inserted else { return }
    defer {
      if api.token == token && readDay == day { inFlightReads.remove(post) }
    }
    do {
      let _: Empty = try await api.call("posts/" + post + "/view", "PUT", [:])
      if api.token == token && readDay == day { submittedReads.insert(post) }
    } catch
    { /* Browsing is independent of the optional activity counter. The next qualifying visit may retry. */
    }
  }
  private func consumeLink() {
    guard let pendingLink, me != nil else { return }
    self.pendingLink = nil
    home()
    navigate(pendingLink)
  }
  func openURL(_ url: URL) {
    pendingLink = nil
    home()
    guard url.scheme?.lowercased() == "catsdogs", url.user == nil, url.password == nil, url.port == nil else {
      return
    }
    let parts = url.pathComponents.filter { $0 != "/" }
    func safe(_ value: String) -> Bool {
      (1...128).contains(value.utf8.count)
        && value.utf8.allSatisfy {
          (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
            || $0 == 95
        }
    }
    if url.host == "profile", parts.count == 1, safe(parts[0]) {
      pendingLink = .sharedProfile(parts[0])
    } else if url.host == "post", let post = parts.first, safe(post),
      parts.count == 1 || (parts.count == 3 && parts[1] == "comment" && safe(parts[2]))
    {
      let values =
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter {
          $0.name == "commentId"
        }
        ?? []
      guard values.count <= 1 else { return }
      if let queryID = values.first {
        guard let comment = queryID.value, safe(comment), parts.count == 1 || parts[2] == comment
        else {
          return
        }
        pendingLink = .post(post, comment)
      } else {
        pendingLink = .post(post, parts.count == 3 ? parts[2] : nil)
      }
    }
    consumeLink()
  }
}
func decodeImage(_ data: Data, maximum: Int) throws -> UIImage {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
    let image = CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximum,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  else {
    throw Issue(message: "无法读取这张图片，请换一张照片。")
  }
  return UIImage(cgImage: image)
}

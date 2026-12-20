#if CATS_DOGS_ONLINE_TESTING
import SwiftUI

@main struct CatsDogsOnlineApp: App {
    @StateObject private var cloud = SparkBackend()
    var body: some Scene {
        WindowGroup {
            Group {
                if cloud.starting { ProgressView("正在打开 \(appDisplayName)…") }
                else if !cloud.startupError.isEmpty {
                    ContentUnavailableView { Label("无法打开测试环境", systemImage: "exclamationmark.triangle") }
                        description: { Text(cloud.startupError) } actions: { Button("重试") { cloud.open() } }
                } else if let user = cloud.identity { SparkHome().id(user.uid) }
                else { SparkLogin() }
            }.environmentObject(cloud).tint(.accentInk).task { cloud.open() }
        }
    }
}

private struct SparkLogin: View {
    @EnvironmentObject var cloud: SparkBackend
    @FocusState private var passwordFocused: Bool
    @State private var register = false
    @State private var email = ""
    @State private var password = ""
    @State private var issue = ""
    @State private var busy = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: appDisplayName).font(.system(size: 49, weight: .black, design: .rounded))
                                .lineLimit(1).minimumScaleFactor(0.6)
                            Text("线上文字测试").font(.headline).foregroundStyle(Color.accentInk)
                        }
                        Spacer()
                        Image("catsdogs_mark").resizable().scaledToFill().frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 20)).accessibilityHidden(true)
                    }.padding(.vertical, 14)
                    Picker("账号操作", selection: $register) {
                        Text("登录").tag(false); Text("注册").tag(true)
                    }.pickerStyle(.segmented)
                    Field("邮箱") {
                        TextField("name@example.com", text: $email).keyboardType(.emailAddress)
                            .textContentType(.username).textInputAutocapitalization(.never)
                            .autocorrectionDisabled().accessibilityIdentifier("spark-email")
                    }
                    Field("密码") {
                        SecureField(register ? "至少 6 位" : "输入密码", text: $password)
                            .textContentType(register ? .newPassword : .password)
                            .focused($passwordFocused).accessibilityIdentifier("spark-password").submitLabel(.go)
                            .onSubmit { if canSubmit { Task { await submit() } } }
                    }
                    InlineError(message: issue)
                    ActionButton(title: register ? "创建测试账号" : "登录 " + appDisplayName,
                                 busy: busy, disabled: !canSubmit) { Task { await submit() } }
                        .accessibilityIdentifier("spark-auth-submit")
                    Text("此版本使用 Firebase 测试账号。已登录的测试者可看到你发布的帖子、评论和互动。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: 460).padding(24).frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively).disabled(busy)
                .onChange(of: register) { _, _ in password = ""; issue = "" }
        }
    }
    private var canSubmit: Bool { !busy && !email.trimmed.isEmpty && !password.isEmpty }
    private func submit() async {
        guard canSubmit else { return }
        if register && password.count < 6 { issue = "请使用至少 6 位的密码。"; return }
        issue = ""; busy = true; defer { busy = false }
        do { try await cloud.signIn(email: email.trimmed, password: password, register: register) }
        catch { issue = error.localizedDescription }
    }
}

@MainActor private final class SparkPage: ObservableObject {
    @Published var items: [SparkEntry] = []
    @Published var loading = false
    @Published var more = false
    @Published var issue = ""
    private var ticket = UUID()
    func fetch(_ cloud: SparkBackend, post: SparkEntry? = nil, append: Bool = false) async {
        if append && (loading || !more) { return }
        let current = UUID(); ticket = current
        loading = true; issue = ""
        defer { if ticket == current { loading = false } }
        do {
            let values = try await cloud.entries(post: post, after: append ? items.last : nil)
            guard current == ticket, !Task.isCancelled else { return }
            let old = append ? Set(items.map(\.id)) : Set<String>()
            items = (append ? items : []) + values.filter { !old.contains($0.id) }
            more = values.count == 20
        } catch {
            if ticket == current && !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}

private struct SparkRow: View {
    let entry: SparkEntry
    var condensed = false
    var isComment = false
    @EnvironmentObject var cloud: SparkBackend
    var body: some View {
        let name = entry.author == cloud.identity?.uid ? "我" : "用户 " + entry.author.prefix(6)
        HStack(alignment: .top, spacing: 10) {
            Avatar(name: name, size: condensed ? 30 : 38)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(name).font(.subheadline.bold())
                    Spacer(minLength: 6)
                    if isComment, let date = entry.date { Text(date, style: .relative).font(.caption).foregroundStyle(.secondary) }
                }
                if !isComment { PostOriginLine(model: entry.deviceModel, city: entry.locationCity, date: entry.date) }
                StickerText(entry.text).font(.body).lineLimit(condensed ? nil : 8)
            }
        }.padding(.vertical, 4).foregroundStyle(.primary)
    }
}

private enum SparkSheet: String, Identifiable { case compose, profile; var id: Self { self } }

private struct SparkHome: View {
    @EnvironmentObject var cloud: SparkBackend
    @StateObject private var page = SparkPage()
    @State private var sheet: SparkSheet?
    @State private var draft = ""
    @State private var requestId = UUID()
    @State private var cityChoice = PostCityChoice()
    @State private var issue = ""
    var body: some View {
        NavigationStack {
            List {
                if page.items.isEmpty, !page.loading, page.issue.isEmpty {
                    ContentUnavailableView("还没有文字帖", systemImage: "text.bubble", description: Text("发一篇帖子，开启讨论。"))
                }
                ForEach(page.items) { post in
                    NavigationLink(value: post) { SparkRow(entry: post) }
                        .accessibilityIdentifier("spark-post-" + String(post.path.split(separator: "/").last ?? ""))
                }
                status
                if page.more && !page.loading {
                    Button("加载更多") { Task { await page.fetch(cloud, append: true) } }
                }
            }.listStyle(.plain)
                .refreshable { await page.fetch(cloud) }
                .task { await page.fetch(cloud) }
                .navigationTitle("cats&dogs").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    TimelineBrand()
                    ToolbarItem(placement: .principal) { Text("") }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { sheet = .profile } label: { Label("我", systemImage: "person.crop.circle") }
                            .accessibilityIdentifier("spark-profile")
                    }
                }
                .safeAreaInset(edge: .bottom, alignment: .trailing) {
                    Button { sheet = .compose } label: {
                        Label("发帖", systemImage: "square.and.pencil").font(.headline)
                    }.actionCapsule(prominent: true)
                        .padding([.trailing, .bottom], 12).accessibilityIdentifier("spark-compose")
                }
                .navigationDestination(for: SparkEntry.self) { post in SparkThread(post: post) }
                .sheet(item: $sheet) { item in
                    switch item {
                    case .compose:
                        SparkComposer(text: $draft, requestId: $requestId, choice: $cityChoice, post: nil) {
                            sheet = nil
                            Task { await page.fetch(cloud) }
                        }
                    case .profile:
                        NavigationStack {
                            Form {
                                Section("测试账号") {
                                    LabeledContent("邮箱", value: cloud.identity?.email ?? "")
                                    LabeledContent("服务", value: "Firebase")
                                }
                                Button("退出登录", role: .destructive) {
                                    do { try cloud.signOut(); sheet = nil } catch { issue = error.localizedDescription }
                                }.accessibilityIdentifier("spark-signout")
                                InlineError(message: issue)
                            }.navigationTitle("我")
                                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { sheet = nil } } }
                        }
                    }
                }
        }
    }
    @ViewBuilder private var status: some View {
        if page.loading { ProgressView().frame(maxWidth: .infinity) }
        if !page.issue.isEmpty {
            InlineError(message: page.issue)
            Button("重试") { Task { await page.fetch(cloud) } }
        }
    }
}

private struct SparkComposer: View {
    @Binding var text: String
    @Binding var requestId: UUID
    @Binding var choice: PostCityChoice
    @State private var locating = false
    var post: SparkEntry?
    let published: () -> Void
    @EnvironmentObject var cloud: SparkBackend
    @Environment(\.dismiss) var dismiss
    @State private var focused = false
    @StateObject private var formatting = TextFormatting()
    @State private var busy = false
    @State private var issue = ""
    private var limit: Int { post == nil ? 3000 : 1000 }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                EditorTextView(text: $text, control: formatting, placeholder: post == nil ? "贴文正文" : "评论正文",
                               allowWriting: true, identifier: "spark-body", fillsSpace: true, focus: $focused)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).disabled(busy)
                if post == nil, let uid = cloud.identity?.uid {
                    PostOriginPicker(choice: $choice, locating: $locating, preferenceKey: "spark.autoCity." + uid)
                        .disabled(busy)
                }
                HStack {
                    StickerButton(control: formatting, limit: limit, comment: post != nil)
                        .disabled(busy || formatting.interacting)
                    Text("\(text.trimmed.unicodeScalars.count) / \(limit)").font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                }
                InlineError(message: issue)
            }.padding()
                .navigationTitle(post == nil ? "发布文字帖" : "发表评论").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(busy ? "发表中…" : "发表") { Task { await publish() } }
                            .buttonStyle(.borderedProminent).tint(.actionFill)
                            .disabled(busy || locating || formatting.interacting || text.trimmed.isEmpty || text.trimmed.unicodeScalars.count > limit)
                            .accessibilityIdentifier("spark-publish")
                    }
                }.onAppear { focused = true }.onChange(of: text) { _, _ in requestId = UUID() }
                .onChange(of: choice.city) { _, _ in requestId = UUID() }
                .interactiveDismissDisabled(busy)
        }
    }
    private func publish() async {
        guard !busy else { return }
        busy = true; issue = ""; defer { busy = false }
        do {
            try await cloud.publish(text: text.trimmed, id: requestId, post: post, city: choice.city)
            text = ""; choice = PostCityChoice(); requestId = UUID()
            published()
        } catch { issue = error.localizedDescription }
    }
}

private struct SparkThread: View {
    let post: SparkEntry
    @EnvironmentObject var cloud: SparkBackend
    @StateObject private var page = SparkPage()
    @State private var reaction: Int?
    @State private var voting = false
    @State private var composing = false
    @State private var draft = ""
    @State private var issue = ""
    @State private var requestId = UUID()
    var body: some View {
        List {
            Section {
                SparkRow(entry: post, condensed: true)
                HStack(spacing: 12) {
                    reactionButton(1, "猫猫赞")
                    reactionButton(-1, "狗狗赞")
                    Spacer(minLength: 0)
                    Button { composing = true } label: { Label("评论", systemImage: "text.bubble").tapTarget() }
                        .accessibilityIdentifier("spark-reply")
                }.buttonStyle(.borderless)
                if !issue.isEmpty {
                    InlineError(message: issue)
                    Button("重新读取互动") { Task { await readVote() } }
                }
            }
            Section("评论") {
                ForEach(page.items) { entry in
                    SparkRow(entry: entry, condensed: true, isComment: true)
                        .accessibilityIdentifier("spark-comment-" + String(entry.path.split(separator: "/").last ?? ""))
                }
                if page.loading { ProgressView() }
                else if !page.issue.isEmpty {
                    InlineError(message: page.issue)
                    Button("重试") { Task { await page.fetch(cloud, post: post) } }
                } else if page.items.isEmpty { Text("还没有评论").foregroundStyle(.secondary) }
                if page.more && !page.loading { Button("加载更多评论") { Task { await page.fetch(cloud, post: post, append: true) } } }
            }
        }.listStyle(.insetGrouped).navigationTitle("贴文详情").navigationBarTitleDisplayMode(.inline)
            .task { await readVote(); await page.fetch(cloud, post: post) }
            .refreshable { await readVote(); await page.fetch(cloud, post: post) }
            .sheet(isPresented: $composing) {
                SparkComposer(text: $draft, requestId: $requestId, choice: .constant(PostCityChoice()), post: post) {
                    composing = false
                    Task { await page.fetch(cloud, post: post) }
                }
            }
    }
    private func reactionButton(_ value: Int, _ title: String) -> some View {
        Button {
            Task {
                guard !voting, let current = reaction else { return }
                voting = true; defer { voting = false }
                do {
                    reaction = try await cloud.vote(on: post, set: current == value ? 0 : value)
                    issue = ""
                    UISelectionFeedbackGenerator().selectionChanged()
                } catch { issue = error.localizedDescription }
            }
        } label: {
            HStack(spacing: 5) {
                ReactionSymbol(kind: value == 1 ? .cat : .dog, selected: reaction == value)
                Text(title)
            }.tapTarget()
        }.foregroundStyle(value == 1 ? PetKind.cat.ink : PetKind.dog.ink)
            .accessibilityAddTraits(reaction == value ? .isSelected : [])
            .disabled(voting || reaction == nil)
            .accessibilityValue(reaction == value ? "已选" : "未选")
            .accessibilityIdentifier(value == 1 ? "spark-like" : "spark-dislike")
    }
    private func readVote() async {
        guard !voting else { return }
        voting = true; defer { voting = false }
        do { reaction = try await cloud.vote(on: post); issue = "" }
        catch { issue = error.localizedDescription }
    }
}
#endif

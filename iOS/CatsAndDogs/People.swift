import SwiftUI

struct MeView: View {
    @State private var profileLoadFailed = false
    @State private var editingAvatar: Person?
    @EnvironmentObject private var store: Store
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            if let me = store.me {
                VStack(alignment: .leading, spacing: 14) {
                    let header = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 12))
                        : AnyLayout(HStackLayout(spacing: 12))
                    header {
                        Button { editingAvatar = me } label: {
                            EditableAvatar(name: me.name, value: me.avatar ?? "", size: 58)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("更换头像")
                        .accessibilityValue(AvatarImages.label(me.avatar ?? ""))
                        .accessibilityIdentifier("me-avatar")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button { store.navigate(.profile) } label: {
                            Label("编辑个人资料", systemImage: "pencil")
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .actionCapsule(prominent: false)
                        .accessibilityLabel("编辑个人资料")
                        .layoutPriority(1)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(me.name).font(.title.bold()).foregroundStyle(Color.ink)
                        if !me.bio.isEmpty {
                            Text(InlineLink.styled(AttributedString(me.bio))).font(.body).foregroundStyle(Color.mutedInk).opensInlineLinks()
                        }
                        ProfileDetails(city: me.city ?? "", website: me.website ?? "")
                    }
                    let columns = typeSize.isAccessibilitySize ? 2 : 4
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns),
                              alignment: .leading, spacing: 12) {
                        if let publication = me.publication {
                            Button { store.navigate(.myPosts) } label: {
                                metric("公开发布", value: publication.postCount.formatted())
                            }.buttonStyle(.plain)
                        }
                        if let count = me.followingCount { connections(.following, count: count) }
                        if let count = me.followerCount { connections(.followers, count: count) }
                        metric("综合分", value: me.score?.display ?? "—")
                    }
                }
                .padding(.vertical, 9)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.timelineSurface)

                PetAffinityCard(affinity: me.petAffinity, loadFailed: profileLoadFailed)
                    .listRowBackground(Color.timelineSurface)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))

                Section {
                    link("查看我的公开主页", "person.text.rectangle", .publicSelf)
                    link("我的帖子", "text.alignleft", .myPosts)
                    link("互动通知", "bell", .notices)
                }
                Section {
                    link("设置", "gearshape", .settings).accessibilityIdentifier("open-settings")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.timelineSurface)
        .navigationTitle("我").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Destination.profileSharing) { Image(systemName: "link") }
                    .accessibilityLabel("主页分享链接")
            }
        }
        .task(id: store.tab == .me ? store.changeCount : nil) {
            if store.tab == .me { await reloadProfile() }
        }
        .sheet(item: $editingAvatar) { OwnAvatarSheet(profile: $0) }
        .refreshable { await reloadProfile() }
    }

    private func reloadProfile() async {
        do {
            try await store.reloadMe()
            if !Task.isCancelled { profileLoadFailed = false }
        } catch {
            if !Task.isCancelled { profileLoadFailed = true }
        }
    }

    private func connections(_ mode: ConnectionList, count: Int) -> some View {
        Button { store.navigate(.connections(mode)) } label: {
            metric(mode.title, value: count.formatted())
        }.buttonStyle(.plain).accessibilityIdentifier("connections-" + mode.rawValue)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit().foregroundStyle(Color.ink)
            Text(title).font(.caption).foregroundStyle(Color.mutedInk)
        }
        .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title).accessibilityValue(value)
    }

    private func link(_ title: String, _ symbol: String, _ route: Destination) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .frame(width: 24)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color.mutedInk)
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(Color.ink)
            }
            .padding(.vertical, 5)
        }
        .listRowBackground(Color.timelineSurface)
        .listRowSeparatorTint(Color.timelineLine)
    }
}
struct AppSettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.openURL) private var openURL
    @AppStorage("petReactionAnimations") private var reactionAnimations = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmClear = false
    @State private var bytes = 0
    @State private var cleared: Int?
    @State private var clearing = false

    var body: some View {
        List {
            Section("账号与隐私") {
                NavigationLink(value: Destination.profile) { Label("编辑个人资料", systemImage: "person.crop.square") }
                NavigationLink(value: Destination.account) { Label("账号设置", systemImage: "person.badge.key") }
                NavigationLink(value: Destination.blocks) { Label("黑名单管理", systemImage: "hand.raised") }
                    .accessibilityIdentifier("settings-blocks")
            }
            Section("通用") {
                InterestIconControl()
                NavigationLink(value: Destination.aiSettings) { Label("AI 与语言", systemImage: "globe") }
                    .accessibilityIdentifier("open-ai-settings")
                Toggle(isOn: $reactionAnimations) {
                    Label("猫狗赞动画", systemImage: "pawprint")
                    if reduceMotion { Text("已遵循系统的减少动态效果设置") }
                }.accessibilityIdentifier("settings-animations")
                Button {
                    bytes = store.cacheBytes
                    cleared = nil
                    confirmClear = true
                } label: {
                    LabeledContent {
                        Text(formatted(bytes)).monospacedDigit().foregroundStyle(.secondary)
                    } label: { Label("清理缓存", systemImage: "internaldrive") }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(Color.ink)
                .accessibilityIdentifier("settings-clear-cache").disabled(clearing)
                if let cleared {
                    Label(cleared == 0 ? "已清理缓存" : "已清理约 " + formatted(cleared),
                          systemImage: "checkmark.circle.fill")
                        .font(.footnote).foregroundStyle(Color.fern).accessibilityIdentifier("cache-cleared")
                    if bytes > 0 {
                        Text("系统可能保留少量缓存索引。").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            AutomaticCitySettings(preferenceKey: store.editor.cityPreferenceKey)
            Section("通知") {
                NavigationLink(value: Destination.notices) { Label("互动通知", systemImage: "bell") }
                Button("系统通知设置", systemImage: "gearshape") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            }
            Section {
                NavigationLink(value: Destination.support) { Label("权益与客服", systemImage: "questionmark.bubble") }
                NavigationLink { AboutPage() } label: { Label("关于 " + appDisplayName, systemImage: "info.circle") }
            }
        }
        .navigationTitle("设置")
        .onAppear { bytes = store.cacheBytes; cleared = nil }
        .confirmationDialog("清理缓存？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("确认清理") {
                let before = store.cacheBytes
                store.clearCache()
                clearing = true
                Task { @MainActor in
                    // URLCache flushes its disk store asynchronously.
                    try? await Task.sleep(for: .milliseconds(250))
                    bytes = store.cacheBytes
                    cleared = max(0, before - bytes)
                    clearing = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清理图片和网络缓存，保留登录状态、草稿、偏好设置和语言包。")
        }
    }
    private func formatted(_ bytes: Int) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

private struct AboutPage: View {
    @State private var information: CommunityPage?
    private var version: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String ?? "—") +
            " (" + (info?["CFBundleVersion"] as? String ?? "—") + ")"
    }
    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image("catsdogs_mark").resizable().scaledToFill().frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 19)).accessibilityHidden(true)
                    Text(petWordmark(appDisplayName)).font(.title2.bold())
                    Text(version).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(.vertical, 12).frame(maxWidth: .infinity)
            }
            Section {
                ForEach(CommunityPage.allCases) { page in
                    Button { information = page } label: { Label(page.title, systemImage: page.symbol) }
                }
            }
        }
        .navigationTitle("关于").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $information) { CommunityInformation(page: $0) }
    }
}

private struct AutomaticCitySettings: View {
    @AppStorage private var automatic: Bool

    init(preferenceKey: String) {
        _automatic = AppStorage(wrappedValue: false, preferenceKey)
    }

    var body: some View {
        Section {
            Toggle(isOn: $automatic) {
                Label("自动添加城市", systemImage: "location")
            }.accessibilityIdentifier("settings-auto-city")
        } header: {
            Text("发布位置")
        } footer: {
            Text("开启后，新帖和转发会显示城市，可在发布前移除。")
        }
    }
}

struct AILanguageSettings: View {
    @EnvironmentObject private var store: Store
    var body: some View {
        Form {
            Section {
                PreferenceToggle(title:"使用系统 AI", identifier:"ai-master", enabled:$store.languagePreferences.enabled)
            }
            Section("写作") {
                PreferenceToggle(title:"Apple Intelligence 写作工具", identifier:"ai-writing", enabled:$store.languagePreferences.writing)
                if !TextFormatting.systemSupported { Text("此设备暂不支持写作工具").font(.footnote).foregroundStyle(.secondary) }
            }.disabled(!store.languagePreferences.enabled)
            Section("翻译") {
                if #available(iOS 17.4, *) {
                    PreferenceToggle(title:"使用 Apple 翻译", identifier:"ai-translation", enabled:$store.languagePreferences.translation)
                }
                if #available(iOS 18, *) {
                    PreferenceToggle(title:"自动翻译外语内容", identifier:"automatic-translation", enabled:$store.languagePreferences.automatic)
                        .disabled(!store.languagePreferences.translation)
                    ForEach(store.languagePreferences.originalLanguages.sorted(), id: \.self) { code in
                        HStack {
                            Text((Locale.current.localizedString(forLanguageCode: code) ?? code) + " · 总是显示原文")
                            Spacer()
                            Button("恢复翻译") { store.languagePreferences.originalLanguages.remove(code) }
                                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                               .accessibilityIdentifier("restore-translation-" + code)
                        }
                    }
                } else if #available(iOS 17.4, *) {
                    Text("在外语帖子或评论下轻点翻译，打开 Apple 翻译面板。").font(.footnote).foregroundStyle(.secondary)
                } else { Text("应用内翻译需要 iOS 17.4 或更高版本。").font(.footnote).foregroundStyle(.secondary) }
            }.disabled(!store.languagePreferences.enabled)
            Section("语音评论") {
                PreferenceToggle(title:"使用设备语音转写", identifier:"ai-speech", enabled:$store.languagePreferences.speech)
            }.disabled(!store.languagePreferences.enabled)
            Section("原创作品与 AI") {
                Text("禁止发布和转发 AI 生成的图片与视频。关闭系统 AI 后仍会检查媒体来源。").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("AI 与语言")
    }
}

struct AccountView: View {
    @EnvironmentObject private var store: Store
    @State private var password = ""
    @State private var deleting = false
    @State private var information: CommunityPage?
    @State private var logout = false
    @State private var confirm = false
    @State private var busy = false
    @State private var error = ""
    var body: some View {
        Form {
            Section("账号") {
                LabeledContent("邮箱", value: store.me?.email ?? "")
                Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right") { logout = true }
            }
            Section("隐私与社区") {
                ForEach(CommunityPage.allCases) { page in
                    Button { information = page } label: { Label(page.title, systemImage: page.symbol) }
                        .accessibilityIdentifier("account-" + page.rawValue)
                }
                Text("你可以在自己的帖子和评论菜单中删除内容，在作者主页屏蔽账号。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                #if CATS_DOGS_PUBLIC
                Text("如需删除测试账号和相关内容，请联系邀请你的测试管理员。")
                #else
                if deleting {
                    SecureField("输入当前密码确认身份", text: $password).textContentType(.password)
                        .accessibilityIdentifier("delete-password").submitLabel(.continue)
                        .onSubmit { if !password.isEmpty && !busy { confirm = true } }
                    Button("继续删除账号", role: .destructive) { confirm = true }.disabled(password.isEmpty || busy)
                    Button("取消") {
                        deleting = false
                        password = ""
                    }
                } else {
                    Button("删除账号", systemImage: "trash", role: .destructive) { deleting = true }
                }
                #endif
                InlineError(message: error)
            } footer: {
                #if !CATS_DOGS_PUBLIC
                Text("删除会移除本机草稿、个人资料、帖子及附件、评论、和互动记录，并结束所有设备的登录。")
                #endif
            }
        }.navigationTitle("账号设置")
            .sheet(item: $information) { CommunityInformation(page: $0) }
            .confirmationDialog("确认退出当前账号？", isPresented: $logout) {
                Button("退出登录", role: .destructive) {
                    Task {
                        do {
                            let _: Empty = try await store.api.call("auth/logout", "POST", [:])
                            store.clear()
                        } catch { self.error = userMessage(error) }
                    }
                }
            } message: {
                Text("退出将清除当前账号在此设备的草稿。")
            }
            .confirmationDialog("永久删除账号及相关内容？", isPresented: $confirm) {
                Button("永久删除", role: .destructive) {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            let _: Empty = try await store.api.call("me", "DELETE", ["password": password])
                            store.eraseHomeUpdates()
                            store.clearLanguagePreferences()
                            store.clear()
                        } catch { self.error = userMessage(error) }
                    }
                }
            } message: {
                Text("一旦删除，账号及相关内容将无法恢复。")
            }
    }
}


private struct PreferenceToggle: View {
    let title, identifier: String
    @Binding var enabled: Bool
    var body: some View {
        HStack {
            Button { enabled.toggle() } label: {
                Text(title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHidden(true)
            Toggle("", isOn: $enabled).labelsHidden().fixedSize().accessibilityLabel(title).accessibilityIdentifier(identifier)
        }
    }
}

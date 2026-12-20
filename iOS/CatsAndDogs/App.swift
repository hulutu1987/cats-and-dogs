import SwiftUI

#if !CATS_DOGS_ONLINE_TESTING
@main struct CatsAndDogsApp: App {
  @UIApplicationDelegateAdaptor(PushDelegate.self) private var push
  @StateObject private var store = Store()
  @StateObject private var iconSync = InterestIconSync()
  private struct IconState: Equatable {
    let account: String?
    let tone: InterestPalette.Tone
    let active: Bool
  }
  private var palette: InterestPalette { InterestPalette(store.me?.petAffinity) }
  private var iconState: IconState {
    IconState(account: store.me?.id, tone: palette.tone,
              active: phase == .active && !store.starting && store.bootError.isEmpty)
  }
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      RootView().modifier(AppWritingPreference(enabled: store.me != nil && store.languagePreferences.useWriting)).environmentObject(store).environmentObject(store.editor).environmentObject(push)
        .environmentObject(iconSync)
        .environment(\.interestPalette, palette)
        .onChange(of: iconState, initial: true) { _, state in
          let key = state.account.map {
            InterestIconSync.preferenceKey(namespace: store.api.localNamespace, account: $0)
          }
          iconSync.update(key: key, tone: state.tone, active: state.active)
        }
        .onAppear { push.bind(store) }
        .onChange(of: store.starting) { _, _ in push.bind(store) }
        .onChange(of: store.me?.id) { _, _ in push.bind(store) }.tint(palette.ink)

        .onOpenURL { store.openURL($0) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
          store.prepareForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
          store.conceal()
        }
        .onChange(of: phase) { _, state in
          if state == .background { store.conceal() }
          if state == .active { store.enterForeground() }
        }
    }
  }
}
#endif
struct RootView: View {
  @Environment(\.interestPalette) private var palette
  @Environment(\.horizontalSizeClass) private var windowWidth
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var widePhoneWindow = false
  @State private var launchInformation: CommunityPage?
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase

  var body: some View {
    Group {
      if store.starting {
        ProgressView("正在打开 \(appDisplayName)…")
      } else if !store.bootError.isEmpty {
        ContentUnavailableView {
          Label("无法验证登录状态", systemImage: "wifi.exclamationmark")
        } description: {
          Text(store.bootError)
        } actions: {
          Button("重试", systemImage: "arrow.clockwise") { Task { await store.start() } }
            .actionCapsule(prominent: true)
          Button("切换账号") { store.clear() }
          Button("隐私政策") { launchInformation = .privacy }
          Button("联系支持") { launchInformation = .support }
        }
      } else if store.me == nil {
        AuthView()
      } else {
        mainTabs
        .overlay {
          if store.rechecking || !store.authorizationError.isEmpty {
            Color.paper.ignoresSafeArea().overlay {
              if store.rechecking {
                ProgressView("验证访问权限…")
              } else {
                VStack {
                  Text(store.authorizationError)
                  Button("重试", systemImage: "arrow.clockwise") { Task { await store.revalidate() } }
                    .actionCapsule(prominent: true)
                  Button("退出登录") { store.clear() }
                }.padding()
              }
            }
          }
        }
        .sheet(item: $store.timelineReport) { ReportView(target: $0) }
        .sheet(item: $store.repostPrompt) { subject in RepostConfirmation(subject: subject) }
        .onChange(of: store.tab) { _, _ in Task { await store.revalidate() } }
        .task(id: phase == .active ? store.api.token : nil) {
          guard phase == .active else { return }
          if store.suspended { store.enterForeground() }
          await store.followChanges()
        }
        .sheet(
          isPresented: Binding(
            get: { !store.recovery.isEmpty }, set: { if !$0 { store.recovery = "" } })
        ) {
          RecoveryView(code: store.recovery) { store.recovery = "" }
        }
      }
    }.sheet(item: $launchInformation) { CommunityInformation(page: $0) }
      .task { if store.starting { await store.start() } }
  }
  @ViewBuilder private var mainTabs: some View {
    if #available(iOS 27, *), UIDevice.current.userInterfaceIdiom == .phone {
      tabs(useBottomDock: widePhoneWindow)
        .background { PhoneWindowLayout { widePhoneWindow = $0 } }
    } else {
      tabs(useBottomDock: UIDevice.current.userInterfaceIdiom == .pad)
    }
  }

  private func select(_ tab: MainTab) {
    guard !store.suspended else { return }
    if tab == .trends { store.trendsPath = [] }
    store.tab = tab
  }

  private func tabs(useBottomDock: Bool) -> some View {
    VStack(spacing: 0) {
      tabPages(useBottomDock: useBottomDock)
      if useBottomDock { bottomDock }
    }
  }

  private func tabPages(useBottomDock: Bool) -> some View {
    TabView(selection: Binding(get: { store.tab }, set: select)) {
      NavigationStack(path: $store.feedPath) {
        FeedView().navigationDestination(for: Destination.self) {
          destination($0).toolbar(.visible, for: .navigationBar)
        }
      }.environment(\.horizontalSizeClass, windowWidth)
        .toolbar(useBottomDock ? .hidden : .automatic, for: .tabBar)
        .tabItem { Label(MainTab.feed.title, systemImage: MainTab.feed.symbol) }.tag(MainTab.feed)
      NavigationStack(path: $store.trendsPath) {
        SearchView(rankingTab: true).navigationDestination(
          for: Destination.self, destination: destination)
      }.environment(\.horizontalSizeClass, windowWidth)
        .toolbar(useBottomDock ? .hidden : .automatic, for: .tabBar)
        .tabItem { Label(MainTab.trends.title, systemImage: MainTab.trends.symbol) }.tag(MainTab.trends)
      NavigationStack(path: $store.mePath) {
        MeView().navigationDestination(for: Destination.self, destination: destination)
      }.environment(\.horizontalSizeClass, windowWidth)
        .toolbar(useBottomDock ? .hidden : .automatic, for: .tabBar)
        .tabItem { Label(MainTab.me.title, systemImage: MainTab.me.symbol) }.tag(MainTab.me)
      NavigationStack(path: $store.editorPath) {
        EditorWorkspace().navigationDestination(for: Destination.self, destination: destination)
      }.environment(\.horizontalSizeClass, windowWidth)
        .toolbar(useBottomDock ? .hidden : .automatic, for: .tabBar)
        .tabItem { Label(MainTab.editor.title, systemImage: MainTab.editor.symbol) }.tag(MainTab.editor)
    }
    .environment(\.horizontalSizeClass, .compact)
  }

  private var bottomDock: some View {
    HStack(spacing: 2) {
      ForEach(MainTab.allCases, id: \.self) { tab in
        let selected = store.tab == tab
        Button {
          if !selected { UISelectionFeedbackGenerator().selectionChanged() }
          select(tab)
        } label: {
          VStack(spacing: 3) {
            Image(systemName: tab.symbol).font(.body.weight(selected ? .bold : .regular))
              .accessibilityHidden(true)
            Text(tab.title).font(.caption.weight(selected ? .bold : .regular))
          }
          .padding(.vertical, 5).frame(maxWidth: .infinity, minHeight: 45)
          .background(selected ? palette.wash : .clear, in: Capsule())
          .foregroundStyle(selected ? palette.ink : .primary)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("bottom-tab-" + tab.title)
      }
    }
    .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: store.tab)
    .padding(4).frame(maxWidth: 420).modifier(BottomDockSurface())
    .padding(.horizontal, 16).padding(.vertical, 5)
  }

  @ViewBuilder private func destination(_ route: Destination) -> some View {
    switch route {
    case .search: SearchView()
    case .post(let id, let comment): DetailView(id: id, target: comment)
    case .discussion(let id): DetailView(id: id, target: nil, opensReplies: true)
    case .author(let id, let postID): PublicProfileView(author: id, contextPost: postID)
    case .publicSelf: PublicProfileView(author: nil, contextPost: nil)
    case .sharedProfile(let token):
      PublicProfileView(author: nil, contextPost: nil, sharedToken: token)
    case .profileSharing: ProfileSharingView()
    case .notices: NoticeView()
    case .myPosts: MineView()
    case .blocks: BlocksView()
    case .support: SupportView()
    case .connections(let mode): ConnectionsView(mode: mode)
    case .settings: AppSettingsView()
    case .aiSettings: AILanguageSettings()
    case .account: AccountView()
    case .profile: EditProfileView()
    }
  }
}


private struct BottomDockSurface: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  @ViewBuilder func body(content: Content) -> some View {
    if reduceTransparency { content.background(Color.softSurface, in: Capsule()) }
    else if #available(iOS 26, *) { content.glassEffect(.regular, in: Capsule()) }
    else { content.background(.regularMaterial, in: Capsule()) }
  }
}

// Read the window itself so focusing a text field and presenting the keyboard cannot switch tab layouts.
private struct PhoneWindowLayout: UIViewRepresentable {
  let changed: (Bool) -> Void
  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.isUserInteractionEnabled = false
    probe.changed = changed
    return probe
  }
  func updateUIView(_ view: Probe, context: Context) { view.changed = changed }

  final class Probe: UIView {
    var changed: ((Bool) -> Void)?
    private var lastWide: Bool?
    override func didMoveToWindow() { super.didMoveToWindow(); measureWindow() }
    override func layoutSubviews() { super.layoutSubviews(); measureWindow() }

    private func measureWindow() {
      guard let frame = window?.bounds, !frame.isEmpty else { return }
      // The wide phone presents its system tabs on a vertical strip along the screen edge.
      let wide = min(frame.width, frame.height) > max(frame.width, frame.height) * 0.60
      guard lastWide != wide else { return }
      lastWide = wide
      Task { @MainActor [weak self] in
        guard let self, self.window != nil, self.lastWide == wide else { return }
        self.changed?(wide)
      }
    }
  }
}

private struct AppWritingPreference: ViewModifier {
  let enabled: Bool
  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 18, *) { content.writingToolsBehavior(enabled ? .automatic : .disabled) }
    else { content }
  }
}

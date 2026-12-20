import SwiftUI
import WebKit

struct InlineLink: Identifiable {
  let text: String
  let range: NSRange
  let url: URL
  var id: Int { range.location }

  // No arbitrary Markdown destinations. The displayed target must be in the user's text.
  private static let candidate = try! NSRegularExpression(
    pattern: #"(?i)(?<![a-z0-9_@./:+-])(?:https?://)?(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+(?:xn--[a-z0-9-]{2,59}|[a-z]{2,63})(?![a-z0-9_@-])(?::[0-9]{1,5})?(?![:@0-9])(?:[/?#][^\s<>"“”‘’「」『』、，。！？；：（）《》【】\x00-\x1F\\]*)?"#)
  private static let trim = CharacterSet(charactersIn: ".,;:!?'…*")
  static func destination(_ value: String) -> URL? {
    let raw = value.trimmed
    guard raw.utf8.count <= 4096, !raw.isEmpty,
          !raw.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control ||
            $0.properties.generalCategory == .format || $0 == "\\" }) else { return nil }
    let address = raw.contains("://") ? raw : "https://" + raw
    guard let url = URL(string: address), let host = url.host?.lowercased(),
          ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
          url.user == nil, url.password == nil, (1...65535).contains(url.port ?? 443),
          host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
          !host.hasSuffix(".internal"), !host.hasSuffix(".localdomain"),
          host.last?.isLetter == true, !host.contains("%"), !host.contains(":"),
          host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
            (1...63).contains($0.count) && $0.first != "-" && $0.last != "-" &&
            $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
          }) else { return nil }
    return url
  }

  static func find(in value: String) -> [InlineLink] {
    let input = value as NSString
    return candidate.matches(in: value, range: NSRange(location: 0, length: input.length)).compactMap { match in
      var raw = input.substring(with: match.range)
      while let last = raw.unicodeScalars.last, trim.contains(last) { raw.removeLast() }
      for (start, end): (Character, Character) in [("(",")"),("[","]"),("{","}")] {
        var surplus = raw.filter { $0 == end }.count - raw.filter { $0 == start }.count
        while surplus > 0 && raw.last == end { raw.removeLast(); surplus -= 1 }
      }
      guard let url = destination(raw) else { return nil }
      return InlineLink(text: raw, range: NSRange(location: match.range.location, length: raw.utf16.count), url: url)
    }
  }

  static func styled(_ value: AttributedString, truncated: Bool = false) -> AttributedString {
    var result = value
    let text = String(value.characters)
    for link in find(in: text) {
      if truncated && NSMaxRange(link.range) == text.utf16.count { continue }
      guard let range = Range(link.range, in: result) else { continue }
      result[range].link = link.url
      result[range].foregroundColor = Color.accentInk
    }
    return result
  }

  func replaced(in value: String, with replacement: String) -> String? {
    guard let span = Range(range, in: value), String(value[span]) == text else { return nil }
    return value.replacingCharacters(in: span, with: replacement)
  }
}

struct EditableLinks: View {
  @Binding var text: String
  var formatting: TextFormatting? = nil
  @State private var selected: InlineLink?
  var body: some View {
    let links = InlineLink.find(in: text)
    if !links.isEmpty {
      ScrollView(.horizontal) {
        HStack(spacing: 8) {
          ForEach(links) { target in
            Button {
              formatting?.editor?.resignFirstResponder()
              selected = target
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "link")
                Text(verbatim: target.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: 200)
                Image(systemName: "pencil").accessibilityHidden(true)
              }
              .font(.subheadline).foregroundStyle(Color.accentInk)
              .padding(.horizontal, 12).padding(.vertical, 7).background(Color.accentWash, in: Capsule())
              .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑链接 " + target.text)
            .accessibilityIdentifier("edit-detected-link-\(target.id)")
          }
        }
      }
      .scrollIndicators(.hidden)
      .sheet(item: $selected) { target in
        LinkCorrection(link: target) { replacement in
          guard let next = target.replaced(in: text, with: replacement) else { return false }
          if let editor = formatting?.editor, editor.markedTextRange == nil {
            editor.render(next, selection: NSRange(location: target.range.location + replacement.utf16.count, length: 0), notify: true)
          }
          text = next
          return true
        }
      }
    }
  }
}

private struct LinkCorrection: View {
  let link: InlineLink
  let apply: (String) -> Bool
  @State private var value = ""
  @State private var failed = false
  @FocusState private var editingURL: Bool
  @Environment(\.dismiss) var dismiss
  var body: some View {
    let clean = value.trimmed
    let complete = InlineLink.find(in: clean).first?.text == clean
    NavigationStack {
      Form {
        Section("网址") {
          HStack(alignment: .top, spacing: 4) {
            TextField("https://", text: $value, axis: .vertical)
              .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
              .lineLimit(1...6).focused($editingURL).accessibilityIdentifier("correct-url")
              .frame(minHeight: 44)
            Button { value = ""; editingURL = true } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44)
            }.buttonStyle(.borderless).accessibilityLabel("清空网址")
              .disabled(value.isEmpty).accessibilityIdentifier("clear-url")
          }
          if failed { Text("原文已更改，请重新选择链接。").foregroundStyle(.red) }
          else if !complete && !clean.isEmpty { Text("请填写有效的网页地址。").foregroundStyle(.red) }
        }
      }
      .navigationTitle("编辑链接").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("应用") {
            if apply(clean) { dismiss() } else { failed = true }
          }.disabled(!complete || clean == link.text).accessibilityIdentifier("apply-link")
        }
      }
    }.onAppear { value = link.text; editingURL = true }.presentationDetents([.medium, .large])
  }
}

enum SharedPostReader {
  // A browser may display arbitrary links. Only a tap on the reader page's
  // own "open" button may send a native navigation request back to this app.
  static func allowsOpen(page: URL, destination: URL, localOrigin: URL? = nil) -> Bool {
    guard page.user == nil, page.password == nil,
          page.path(percentEncoded: true).range(of: #"^/p/[a-f0-9]{32}/?$"#,
                                              options: .regularExpression) != nil,
          destination.absoluteString.range(of: #"^catsdogs://post/[1-9][0-9]{0,18}$"#,
                                           options: .regularExpression) != nil else { return false }
    if let localOrigin {
      return page.scheme == localOrigin.scheme && page.host == localOrigin.host && page.port == localOrigin.port
    }
    return page.scheme == "https" && (page.port ?? 443) == 443
      && ["catsdogs-example.web.app", "catsdogs-example.firebaseapp.com"].contains(page.host ?? "")
  }
}

private struct BrowserTarget: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}

private struct LinkPresenter: ViewModifier {
  @State private var page: BrowserTarget?
  func body(content: Content) -> some View {
    content.environment(\.openURL, OpenURLAction { url in
      guard let url = InlineLink.destination(url.absoluteString) else { return .discarded }
      page = BrowserTarget(url: url)
      return .handled
    }).sheet(item: $page) { LinkReader(initial: $0.url) }
  }
}

extension View {
  func opensInlineLinks() -> some View { modifier(LinkPresenter()) }
}

@MainActor private final class ReaderState: NSObject, ObservableObject, WKNavigationDelegate {
  let web: WKWebView
  @Published var current: URL
  @Published var requestedPost: URL?
  var localOrigin: URL?
  @Published var loading = true
  @Published var problem = false
  @Published var canBack = false
  @Published var canForward = false

  init(url: URL) {
    current = url
    let settings = WKWebViewConfiguration()
    settings.websiteDataStore = .nonPersistent()
    settings.preferences.javaScriptCanOpenWindowsAutomatically = false
    web = WKWebView(frame: .zero, configuration: settings)
    super.init()
    web.navigationDelegate = self
    web.allowsBackForwardNavigationGestures = true
    web.allowsLinkPreview = false
    web.load(URLRequest(url: url))
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    if action.navigationType == .linkActivated, action.sourceFrame.isMainFrame,
       !action.shouldPerformDownload, let page = webView.url, let destination = action.request.url,
       SharedPostReader.allowsOpen(page: page, destination: destination, localOrigin: localOrigin) {
      decisionHandler(.cancel)
      requestedPost = destination
      return
    }
    guard let url = action.request.url, InlineLink.destination(url.absoluteString) != nil,
          !action.shouldPerformDownload else { decisionHandler(.cancel); return }
    if action.targetFrame == nil {
      decisionHandler(.cancel)
      if action.navigationType == .linkActivated { webView.load(URLRequest(url: url)) }
    } else { decisionHandler(.allow) }
  }
  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
    decisionHandler(response.canShowMIMEType ? .allow : .cancel)
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    problem = false
    loading = true
  }
  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { update() }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false; update() }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }
  private func fail(_ error: Error) {
    if (error as NSError).code != NSURLErrorCancelled { problem = true }
    loading = false
  }
  private func update() {
    if let url = web.url, InlineLink.destination(url.absoluteString) != nil { current = url }
    canBack = web.canGoBack
    canForward = web.canGoForward
  }
}

private struct WebSurface: UIViewRepresentable {
  let state: ReaderState
  func makeUIView(context: Context) -> WKWebView { state.web }
  func updateUIView(_ view: WKWebView, context: Context) {}
  static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) {
    uiView.stopLoading()
    uiView.navigationDelegate = nil
  }
}

private struct LinkReader: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @StateObject private var state: ReaderState
  @State private var copied = false
  @State private var openFailed = false
  init(initial: URL) { _state = StateObject(wrappedValue: ReaderState(url: initial)) }

  var body: some View {
    NavigationStack {
      ZStack {
        WebSurface(state: state)
        if state.problem {
          ContentUnavailableView {
            Label("网页暂时无法打开", systemImage: "wifi.exclamationmark")
          } actions: {
            Button("重试") { state.web.load(URLRequest(url: state.current)) }
          }.background(.background)
        }
        if state.loading { ProgressView().padding().background(.regularMaterial, in: Circle()) }
      }
      .navigationTitle(state.current.host ?? "网页").navigationBarTitleDisplayMode(.inline)
      #if !CATS_DOGS_PUBLIC
      .onAppear { state.localOrigin = store.api.base }
      #endif
      .onChange(of: state.requestedPost) { _, destination in
        guard let destination else { return }
        dismiss()
        store.openURL(destination)
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
        ToolbarItem(placement: .bottomBar) {
          Button("后退", systemImage: "chevron.backward") { state.web.goBack() }.disabled(!state.canBack)
        }
        ToolbarItem(placement: .bottomBar) {
          Button("前进", systemImage: "chevron.forward") { state.web.goForward() }.disabled(!state.canForward)
        }
        ToolbarItem(placement: .bottomBar) { Spacer() }
        ToolbarItem(placement: .bottomBar) {
          Button(copied ? "已复制" : "复制链接", systemImage: copied ? "checkmark" : "doc.on.doc") {
            UIPasteboard.general.string = state.current.absoluteString
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            copied = true
          }.accessibilityIdentifier("browser-copy")
        }
        ToolbarItem(placement: .bottomBar) {
          Button("在浏览器中打开", systemImage: "safari") {
            UIApplication.shared.open(state.current, options: [:]) { opened in openFailed = !opened }
          }.accessibilityIdentifier("browser-external")
        }
      }
      .task(id: copied) {
        if copied {
          try? await Task.sleep(for: .seconds(1.6))
          if !Task.isCancelled { copied = false }
        }
      }
      .alert("无法在浏览器中打开", isPresented: $openFailed) { Button("好", role: .cancel) {} }
    }
  }
}

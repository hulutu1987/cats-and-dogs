import SafariServices
import SwiftUI

let communityPolicyVersion = "2026-12-17.3"

enum CommunityPage: String, Identifiable, CaseIterable {
  case privacy, terms, support
  var id: String { rawValue }
  var title: String {
    switch self {
    case .privacy: "隐私政策"
    case .terms: "社区条款"
    case .support: "联系支持"
    }
  }
  var symbol: String {
    switch self {
    case .privacy: "hand.raised"
    case .terms: "text.book.closed"
    case .support: "questionmark.bubble"
    }
  }

  @MainActor func webAddress(service: Service) -> URL? {
    guard self != .terms else { return nil }
    let key = self == .privacy ? "CatsDogsPrivacyURL" : "CatsDogsSupportURL"
    if let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, !value.trimmed.isEmpty {
      return URL(string: value.trimmed).flatMap { allowedWebAddress($0, serviceOrigin: service.base) }
    }
    guard !service.configurationError,
      var origin = URLComponents(url: service.base, resolvingAgainstBaseURL: false)
    else { return nil }
    origin.path = self == .privacy ? "/privacy" : "/support"
    origin.query = nil
    origin.fragment = nil
    return origin.url.flatMap { allowedWebAddress($0, serviceOrigin: service.base) }
  }

  private func allowedWebAddress(_ url: URL, serviceOrigin: URL) -> URL? {
    guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
    if url.scheme?.lowercased() == "https" { return url }
    #if DEBUG && !CATS_DOGS_ONLINE_TESTING
      if url.scheme?.lowercased() == "http" {
        let hostname = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if ["127.0.0.1", "localhost", "::1", "[::1]"].contains(hostname) { return url }
        let configured = serviceOrigin.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if hostname.hasSuffix(".local"), hostname == configured, serviceOrigin.scheme?.lowercased() == "http",
           (url.port ?? 80) == (serviceOrigin.port ?? 80) { return url }
      }
    #endif
    return nil
  }
}

struct CommunityInformation: View {
  let page: CommunityPage
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @State private var webPage: WebAddress?

  var body: some View {
    NavigationStack {
      List {
        switch page {
        case .privacy: privacy
        case .terms: terms
        case .support: support
        }
      }
      .navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }.accessibilityIdentifier("policy-done")
        }
      }
    }
    .sheet(item: $webPage) { page in VisibleWebPage(url: page.url).ignoresSafeArea() }
  }

  private func webButton(_ title: String, identifier: String) -> some View {
    Group {
      if let url = page.webAddress(service: store.api) {
        Button {
          webPage = WebAddress(url: url)
        } label: {
          Label(title, systemImage: "safari")
        }.accessibilityIdentifier(identifier)
      }
    }
  }

  @ViewBuilder private var privacy: some View {
    Section("账号和公开资料") {
      Text("政策版本 " + communityPolicyVersion).font(.footnote).foregroundStyle(.secondary)
      Text("注册时会保存你确认的政策与条款版本和同意时间，永久注销后会删除对应的同意记录。")
      Text("邮箱用于登录，服务以校验值核对密码和恢复码。昵称、简介、自填的所在城市与个人网站、公开帖子和关注及关注者人数对有权访问主页的账号可见。你和对方可以看到彼此的关注关系，只有本人能打开完整关注和关注者列表。屏蔽会双向取消关注。主页分享链接由你开启，也可随时撤销。")
    }
    Section("站外分享与链接") {
      Text("分享或复制公开贴文链接时，会生成可在浏览器查看的页面，包含作者、发帖时间、正文和可用的卡片预览。持有链接的人无需登录即可阅读。转发会保留原作署名。")
      Text("网页链接在应用内打开。目标网站会接收访问请求，可复制当前网址或转到系统浏览器。保存图片或自己的视频时，应用仅申请向相册添加内容的权限。")
    }
    Section("照片、视频和语音") {
      Text("新帖和转发显示设备型号与发布时间。你可以单次添加城市，也可以开启「自动添加城市」。系统在发帖时识别大致位置，社区只收到城市名，帖子读者可见。发布前可以移除城市或关闭自动添加。")
      Text("选择照片时，设备会在转码前检查可读取的来源信息。点击发布后，所选照片或视频会送至 \(appDisplayName) 服务检查来源，识别到 AI 生成内容时会拒绝发布。公开照片、视频和语音评论经人工审核后才对其他读者可见。服务在分发前去除位置、设备等附带元数据。画面或声音本身仍可能透露个人信息。")
      Text("语音评论可先试听、转为文字或移除。启用系统语音转写时，Apple 在设备上处理录音。点击发表后，原音和编辑后的文字会随评论提交。")
    }
    Section("互动、发布和通知") {
      Text("服务将评论、猫猫赞、狗狗赞、转发和关注关联到账号。编辑草稿按账号保存在本机。提交帖子或修改时，服务收到正文和附件。每个账号每天最多发布 3 条短动态（含转发），每周最多发布 1 篇长文。按 UTC 每天零时和周一零时分别重置，剩余次数不结转。修改不占次数，删帖不返还次数。阅读公开帖会按账号、帖子、UTC 日期去重，最多保留 30 天，用于计算浏览量和综合分。其他用户只能查看公开的汇总结果。系统根据近 30 个 UTC 日期内的有效阅读、公开发帖、转发、评论与送赞记录自动计算猫狗兴趣值。兴趣值和阵营只向本人展示，不影响综合分或发帖权限。")
      Text("外语内容由 Apple 的系统语言包翻译。在「我 → 设置 → AI 与语言」可关闭系统 AI，或分别设置写作、翻译与语音转写。写作时，草稿不会发送给 \(appDisplayName)。开启系统通知后，本次登录会话会关联设备推送令牌，可在互动通知页停用。")
    }
    Section("数据控制与联系") {
      Text("在自己的帖子或评论菜单中可删除内容。在「我 → 设置 → 账号设置」可确认密码并永久删除账号。在「我 → 设置 → 权益与客服」可就隐私、举报或数据问题提交工单。")
      webButton("查看网页版隐私政策", identifier: "open-privacy-web")
    }
  }

  @ViewBuilder private var terms: some View {
    Section("发布你有权分享的内容") {
      Text("条款版本 " + communityPolicyVersion).font(.footnote).foregroundStyle(.secondary)
      Text("这些规则适用于昵称、个人简介、帖子、转发、图片、视频、评论与原音。发布前请确认你有权分享作品，以及他人的肖像、声音或个人信息。")
      Text("可以用 AI 校对、润色、翻译和转写语音。禁止发布或转发全部或部分由 AI 生成的图片和视频，包括仅自己可见的帖子。识别到这类附件后，整篇帖子都无法发布。请移除或替换相关附件。")
    }
    Section("共同维护社区") {
      Text("禁止骚扰、威胁、仇恨、欺凌、色情、儿童性剥削、暴力犯罪、诈骗、垃圾广告和泄露他人隐私。不要冒充他人或发布侵权内容。")
    }
    Section("内容审核和处理") {
      Text("服务对提交内容进行检查。显示「待审核」的内容只有作者和授权审核人员可见。平台可移除违规内容，并暂停违规账号的社区权限。你可以在帖子或评论的更多菜单举报，也可在作者主页举报或屏蔽该账号。")
      Text("审核和举报处理结果可在「互动通知」查看。如对决定有异议，请通过「权益与客服」提供相关回执编号及说明。")
    }
  }

  @ViewBuilder private var support: some View {
    Section("联系 \(appDisplayName) 支持") {
      Text("可提交登录、隐私、内容举报或历史权益问题。请保留工单回执，之后可凭回执查询回复。请勿发送密码、恢复码或其他人的私密信息。")
      if page.webAddress(service: store.api) != nil {
        webButton("打开支持表单", identifier: "open-support-web")
      } else {
        Text("此版本尚未提供公开支持网址。已登录用户可在「我 → 设置 → 权益与客服」发送工单。")
          .foregroundStyle(.secondary)
      }
    }
    Section("无法登录") {
      Text("在登录页选择「找回密码」，用注册邮箱和恢复码设置新密码。如果已无法使用恢复码，可通过支持表单说明遇到的问题。")
    }
    Section("举报内容") {
      Text("在帖子或评论旁点更多按钮并选择举报。提交后将显示回执编号。平台处理完成后，可在「互动通知」查看结果。")
      Text("部分文件缺少来源声明。如发现疑似 AI 生成的图片或视频，请在帖子菜单中选择「举报帖子」并说明原因。若自己的作品被误判，请到「我 → 设置 → 权益与客服」提交说明。")
    }
  }
}

private struct WebAddress: Identifiable {
  let url: URL
  var id: URL { url }
}

private struct VisibleWebPage: UIViewControllerRepresentable {
  let url: URL
  @Environment(\.dismiss) private var dismiss
  final class Coordinator: NSObject, SFSafariViewControllerDelegate {
    let dismiss: DismissAction
    init(_ dismiss: DismissAction) { self.dismiss = dismiss }
    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { dismiss() }
  }
  func makeCoordinator() -> Coordinator { Coordinator(dismiss) }
  func makeUIViewController(context: Context) -> SFSafariViewController {
    let controller = SFSafariViewController(url: url)
    controller.delegate = context.coordinator
    return controller
  }
  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

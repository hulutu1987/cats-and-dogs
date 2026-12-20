import SwiftUI

private struct ShareToken: Decodable { let token: String }

struct ProfileSharingView: View {
    @EnvironmentObject private var store: Store
    @State private var token: String?
    @State private var ready = false
    @State private var busy = false
    @State private var confirm = false
    @State private var message = ""
    @State private var error = ""
    var body: some View {
        Form {
            Section {
                Label(token == nil ? "分享链接已关闭" : "分享链接已开启", systemImage: token == nil ? "link.badge.plus" : "link")
                    .font(.headline)
                Text("收到链接的已登录用户可以查看你的公开主页。你可以随时撤销链接。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if let token, let url = URL(string: "catsdogs://profile/" + token) {
                    ShareLink(item: url) { Label("分享主页链接", systemImage: "square.and.arrow.up") }
                    Button {
                        UIPasteboard.general.url = url
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        message = "已复制主页链接"
                    } label: {
                        Label("复制链接", systemImage: "doc.on.doc")
                    }
                    Button("撤销此链接", systemImage: "minus.circle", role: .destructive) { confirm = true }.disabled(busy)
                } else if ready {
                    ActionButton(title: "创建分享链接", busy: busy) { Task { await enable() } }
                }
                if !ready && error.isEmpty { ProgressView("正在检查链接…") }
            }
            if !message.isEmpty { Text(message).foregroundStyle(Color.fern) }
            if !error.isEmpty {
                InlineError(message: error)
                Button("重试") { Task { await load() } }
            }
        }.navigationTitle("主页分享链接").task { await load() }
            .confirmationDialog("撤销后，原链接将无法打开你的主页。", isPresented: $confirm) {
                Button("确认撤销", role: .destructive) { Task { await revoke() } }
            }
    }
    private func load() async {
        do {
            try await store.reloadMe()
            token = store.me?.profileLink
            ready = true
            error = ""
        } catch {
            ready = false
            token = nil
            self.error = userMessage(error)
        }
    }
    private func enable() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let response: ShareToken = try await store.api.call("me/profile-link", "POST", [:])
            token = response.token
            message = ""
            error = ""
        } catch { self.error = userMessage(error) }
    }
    private func revoke() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let _: Empty = try await store.api.call("me/profile-link", "DELETE")
            token = nil
            message = "原分享链接已撤销"
            error = ""
        } catch { self.error = userMessage(error) }
    }
}

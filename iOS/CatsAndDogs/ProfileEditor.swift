import SwiftUI

struct ProfileFields: Equatable {
    var name = ""
    var bio = ""
    var city = ""
    var website = ""
    var avatar = ""

    init() {}
    init(_ profile: Person) {
        name = profile.name
        bio = profile.bio
        city = profile.city ?? ""
        website = profile.website ?? ""
        avatar = profile.avatar ?? ""
    }

    static func normalizedName(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func isSingleLine(_ value: String) -> Bool {
        !value.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: true
            default: false
            }
        }
    }

    static func nicknameError(_ value: String) -> String? {
        let name = normalizedName(value)
        guard !name.isEmpty else { return "请填写昵称。" }
        guard name.utf16.count <= 40 else { return "昵称最多 40 个字符。" }
        guard isSingleLine(value), !name.contains(where: { ".#$[]/".contains($0) }) else {
            return "昵称不能含有 . # $ [ ] / 或换行等控制字符。"
        }
        return nil
    }

    static func publicURL(_ text: String) -> URL? {
        let value = text.trimmed
        guard value.utf16.count <= 200, isSingleLine(value),
              !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              !host.contains(where: { $0.isWhitespace || "/?#@\\".contains($0) }),
              (1...65535).contains(components.port ?? 443),
              let authority = value.dropFirst(8).split(whereSeparator: { "/?#".contains($0) }).first,
              !authority.hasSuffix(":")
        else { return nil }
        return components.url
    }

    var normalized: Self {
        var result = self
        result.name = Self.normalizedName(name)
        result.city = city.trimmed
        result.bio = bio.trimmed
        result.website = website.trimmed
        return result
    }
    var bioError: String? { bio.trimmed.utf16.count > 300 ? "简介最多 300 个字符。" : nil }
    var cityError: String? {
        Self.isSingleLine(city) && city.trimmed.utf16.count <= 60 ? nil : "城市须为单行，最多 60 个字符。"
    }
    var websiteError: String? {
        website.trimmed.isEmpty || Self.publicURL(website) != nil ? nil : "请输入完整的 HTTPS 网址，最多 200 个字符。"
    }
    func updates(from original: ProfileFields) -> [String: String] {
        let prior = original.values
        var changed = values.filter { prior[$0.key] != $0.value }
        if original.avatar != avatar { changed["avatar"] = avatar }
        return changed
    }
    var values: [String: String] {
        let clean = normalized
        return ["name": clean.name, "bio": clean.bio, "city": clean.city, "website": clean.website]
    }
}

extension Store {
    @discardableResult
    func saveProfile(_ changes: [String: String], owner: String) async throws -> Person {
        guard let session = api.token, me?.id == owner else { throw CancellationError() }
        let saved: Person = try await api.call("me", "PATCH", changes)
        guard api.token == session, saved.id == owner, me?.id == owner else { throw CancellationError() }
        if let requested = changes["avatar"], requested != (saved.avatar ?? "") {
            throw Issue(message: "头像未能保存，请稍后重试。")
        }
        acceptProfile(saved)
        await refresh(force: true)
        return saved
    }
}

struct ProfileDetails: View {
    let city: String
    let website: String
    var interactive = true
    var body: some View {
        if !city.trimmed.isEmpty || ProfileFields.publicURL(website) != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !city.trimmed.isEmpty {
                    Label { Text(verbatim: city.trimmed) } icon: { Image(systemName: "mappin") }
                        .foregroundStyle(.secondary)
                }
                if let url = ProfileFields.publicURL(website) {
                    if interactive {
                        Link(destination: url) { websiteLabel }.buttonStyle(.borderless).opensInlineLinks()
                    } else { websiteLabel }
                }
            }.font(.subheadline)
        }
    }
    private var websiteLabel: some View {
        Label { Text(verbatim: website.trimmed).lineLimit(2).truncationMode(.tail) }
            icon: { Image(systemName: "link") }
            .foregroundStyle(Color.accentInk)
    }
}

struct EditProfileView: View {
    private struct NameReply: Decodable { let available: Bool }
    private enum Status: Equatable {
        case idle, checking, available, taken, unavailable
    }
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var original: ProfileFields?
    @State private var fields = ProfileFields()
    @State private var status = Status.idle
    @State private var checked = ""
    @State private var error = ""
    @State private var busy = false
    @State private var discard = false
    @State private var retry = 0
    @State private var editingAvatar = false

    private var candidate: String { ProfileFields.normalizedName(fields.name) }
    private var changed: Bool { original != nil && fields.normalized != original?.normalized }
    private var renamed: Bool { original != nil && candidate != original?.normalized.name }
    private var nameError: String? { ProfileFields.nicknameError(fields.name) }
    private var canSave: Bool {
        changed && !busy && nameError == nil && fields.bioError == nil && fields.cityError == nil &&
            fields.websiteError == nil && (!renamed || (checked == candidate && status == .available))
    }
    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    Button { editingAvatar = true } label: {
                        VStack(spacing: 6) {
                            EditableAvatar(name: candidate, value: fields.avatar, size: 60)
                            Text("更换头像").font(.caption.weight(.medium)).foregroundStyle(Color.accentInk)
                        }
                    }
                    .buttonStyle(.borderless).accessibilityIdentifier("profile-avatar")
                    .accessibilityValue(AvatarImages.label(fields.avatar))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: candidate.isEmpty ? "你的昵称" : candidate)
                            .font(.title3.bold()).foregroundStyle(Color.ink).lineLimit(2)
                        if !fields.bio.trimmed.isEmpty {
                            Text(InlineLink.styled(AttributedString(fields.bio.trimmed))).font(.subheadline).lineLimit(4).opensInlineLinks()
                        }
                        ProfileDetails(city: fields.city, website: fields.website, interactive: false)
                    }
                }.padding(.vertical, 6)
            } header: { Text("公开主页预览") }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    caption("昵称", candidate, 40)
                    TextField("昵称", text: $fields.name).textContentType(.nickname)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("profile-name")
                    nameStatus.font(.footnote)
                }
                VStack(alignment: .leading, spacing: 8) {
                    caption("简介", fields.bio.trimmed, 300)
                    TextField("介绍一下你自己", text: $fields.bio, axis: .vertical)
                        .lineLimit(2...7).accessibilityIdentifier("profile-bio")
                    EditableLinks(text: $fields.bio)
                    if let issue = fields.bioError { InlineError(message: issue) }
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    caption("所在城市", fields.city.trimmed, 60)
                    TextField("所在城市（可选）", text: $fields.city)
                        .textContentType(.addressCity).accessibilityIdentifier("profile-city")
                    if let issue = fields.cityError { InlineError(message: issue) }
                }
                VStack(alignment: .leading, spacing: 8) {
                    caption("个人网站", fields.website.trimmed, 200)
                    TextField("https://example.com", text: $fields.website)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().accessibilityIdentifier("profile-website")
                    if let issue = fields.websiteError { InlineError(message: issue) }
                }
            } footer: { Text("城市和网站会显示在公开主页。留空即可隐藏。") }

            if !error.isEmpty { Section { InlineError(message: error) } }
        }
        .disabled(busy)
        .navigationTitle("编辑资料").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(changed || busy)
        .toolbar {
            if changed || busy {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { discard = true }.disabled(busy)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() }
                else {
                    Button("保存") { Task { await save() } }.disabled(!canSave)
                        .accessibilityLabel("保存资料").accessibilityIdentifier("save-profile")
                }
            }
        }
        .onAppear {
            if original == nil, let me = store.me {
                fields = ProfileFields(me)
                original = fields
            }
        }
        .sheet(isPresented: $editingAvatar) {
            AvatarChooser(name: candidate, value: fields.avatar) { fields.avatar = $0 }
        }
        .onChange(of: fields) { _, _ in if !busy { error = "" } }
        .task(id: [fields.name, String(retry)]) { await checkName() }
        .confirmationDialog("放弃未保存的修改？", isPresented: $discard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
    }

    private func caption(_ title: String, _ text: String, _ limit: Int) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.medium))
            Spacer()
            Text("\(text.utf16.count)/\(limit)").font(.caption.monospacedDigit())
                .foregroundStyle(text.utf16.count > limit ? Color.coral : Color.mutedInk)
        }
    }

    @ViewBuilder private var nameStatus: some View {
        if let nameError, original != nil { InlineError(message: nameError) }
        else if renamed && checked == candidate {
            switch status {
            case .idle: EmptyView()
            case .checking:
                HStack { ProgressView().controlSize(.small); Text("正在检查昵称…") }.foregroundStyle(.secondary)
            case .available:
                Label("昵称可用", systemImage: "checkmark.circle.fill").foregroundStyle(Color.fern)
                    .accessibilityIdentifier("nickname-available")
            case .taken:
                InlineError(message: "昵称已被使用，请换一个。").accessibilityIdentifier("nickname-taken")
            case .unavailable:
                Button("暂时无法检查昵称，轻点重试") { retry &+= 1 }.buttonStyle(.borderless)
            }
        }
    }

    private func checkName() async {
        let requested = candidate
        checked = requested
        guard renamed, nameError == nil else { status = .idle; return }
        status = .checking
        do {
            try await Task.sleep(for: .milliseconds(350))
            let reply: NameReply = try await store.api.call("me/name-availability", query: [
                URLQueryItem(name: "name", value: requested)
            ])
            guard !Task.isCancelled, requested == candidate else { return }
            status = reply.available ? .available : .taken
        } catch {
            if !Task.isCancelled, requested == candidate { status = .unavailable }
        }
    }
    private func save() async {
        guard canSave, let prior = original, let owner = store.me?.id else { return }
        busy = true
        error = ""
        defer { busy = false }
        do {
            let result = try await store.saveProfile(fields.updates(from: prior), owner: owner)
            original = ProfileFields(result)
            fields = ProfileFields(result)
            dismiss()
        } catch let failure as ServiceError where failure.error == "nickname_taken" && renamed {
            status = .taken
        } catch {
            self.error = userMessage(error)
        }
    }
}

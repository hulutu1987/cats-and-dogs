import SwiftUI

struct RecoveryView: View {
  let code: String
  let done: () -> Void
  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 22) {
        Image(systemName: "key.fill").font(.largeTitle).foregroundStyle(Color.fern)
        Text("保存恢复码").font(.largeTitle.bold())
        Text("忘记密码时，输入邮箱和这串恢复码即可重设密码。请把它保存在只有你能访问的地方。")
        Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
          .padding().frame(maxWidth: .infinity).background(
            Color.mintPaper, in: RoundedRectangle(cornerRadius: 16))
        ActionButton(title: "我已保存", action: done)
      }.padding(24)
    }.interactiveDismissDisabled()
  }
}
struct AuthView: View {
  @EnvironmentObject private var store: Store
  @State private var mode = 0
  @State private var email = ""
  @State private var password = ""
  @State private var name = ""
  @State private var code = ""
  @State private var error = ""
  @State private var resetCode = ""
  @State private var busy = false
  @State private var acceptedRules = false
  @State private var avatar = ""
  @State private var editingAvatar = false
  @State private var information: CommunityPage?
  @FocusState private var passwordFocused: Bool
  @State private var resetMailSent = false
  private var emailReset: Bool {
    #if CATS_DOGS_PUBLIC
    return mode == 2
    #else
    return false
    #endif
  }
  private var canSubmit: Bool {
    if emailReset { return !email.trimmed.isEmpty }
    return !email.trimmed.isEmpty && !password.isEmpty
      && (mode != 1 || (ProfileFields.nicknameError(name) == nil && acceptedRules)) && (mode != 2 || !code.trimmed.isEmpty)
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
              Text(petWordmark(appDisplayName)).font(.system(size: 50, weight: .black, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.62)
                .foregroundStyle(
                  Color.sea)
              #if CATS_DOGS_PUBLIC
              Text("公网测试 · 仅限受邀账号").font(.headline).foregroundStyle(Color.fern)
              #else
              Text("图文社区").font(.headline).foregroundStyle(Color.fern)
              #endif
            }
            Spacer()
            Image("catsdogs_mark").resizable().scaledToFill().frame(width: 98, height: 98)
              .clipShape(RoundedRectangle(cornerRadius: 24)).accessibilityHidden(true)
          }.padding(.top, 30)
          Picker("账号操作", selection: $mode) {
            Text("登录").tag(0)
            Text("注册").tag(1)
            Text("找回密码").tag(2)
          }.pickerStyle(.segmented).disabled(busy)
          if mode == 1 {
            Button { editingAvatar = true } label: {
              HStack(spacing: 14) {
                EditableAvatar(name: name, value: avatar, size: 54)
                Text(avatar.isEmpty ? "选择头像" : "更换头像").font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
              }
              .foregroundStyle(Color.accentInk).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(busy).accessibilityIdentifier("register-avatar")
            .accessibilityValue(AvatarImages.label(avatar))
          }
          VStack(alignment: .leading, spacing: 13) {
            Field("邮箱") {
              TextField("name@example.com", text: $email).textContentType(.username)
                .keyboardType(.emailAddress).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("auth-email")
            }
            if mode == 1 {
              Field("昵称") {
                TextField("社区中展示的名字", text: $name).accessibilityIdentifier("auth-name")
                if !name.isEmpty, let reason = ProfileFields.nicknameError(name) { InlineError(message: reason) }
              }
            }
            if emailReset {
              Text("通过注册邮箱接收密码重置链接。").font(.footnote).foregroundStyle(.secondary)
            } else {
              if mode == 2 {
                Field("恢复码") {
                  SecureField("注册或重设密码时保存的恢复码", text: $code)
                    // Keep AutoFill from treating this code as the new password's confirmation.
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .accessibilityIdentifier("auth-recovery-code")
                }
              }
              Field(mode == 2 ? "新密码" : "密码") {
                SecureField(mode == 0 ? "输入密码" : "设置账号密码", text: $password)
                  .textContentType(mode == 0 ? .password : .newPassword)
                  .focused($passwordFocused).submitLabel(.go)
                  .onSubmit {
                    if canSubmit { Task { await submit() } } else { passwordFocused = false }
                  }
                  .accessibilityIdentifier("auth-password")
              }
            }
          }
          if mode == 1 {
            Toggle("我已阅读隐私政策，并同意社区条款", isOn: $acceptedRules)
              .font(.subheadline).accessibilityIdentifier("accept-community-rules")
          }
          #if CATS_DOGS_PUBLIC
          if resetMailSent { Text("请查看邮箱并按邮件中的链接重设密码。").font(.footnote).foregroundStyle(.secondary) }
          #endif
          InlineError(message: error)
          ActionButton(
            title: ["登录 " + appDisplayName, "创建账号", "重设密码"][mode], busy: busy,
            disabled: !canSubmit
          ) {
            Task { await submit() }
          }.accessibilityIdentifier("auth-submit")
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { policyButtons }
            VStack(alignment: .leading, spacing: 2) { policyButtons }
          }
        }.padding(24).frame(maxWidth: 500).frame(maxWidth: .infinity)
      }.scrollDismissesKeyboard(.interactively).background(Color.paper).onChange(of: mode) { _, _ in
        password = ""
        code = ""
        acceptedRules = false
        resetMailSent = false
        error = ""
      }
      .sheet(isPresented: Binding(get: { !resetCode.isEmpty }, set: { if !$0 { resetCode = "" } }))
      {
        RecoveryView(code: resetCode) {
          resetCode = ""
          mode = 0
        }
      }
      .sheet(isPresented: $editingAvatar) {
        AvatarChooser(name: name, value: avatar) { avatar = $0 }
      }
      .sheet(item: $information) { CommunityInformation(page: $0) }
    }
  }
  @ViewBuilder private var policyButtons: some View {
    ForEach(CommunityPage.allCases) { page in
      Button {
        passwordFocused = false
        information = page
      } label: {
        Text(page.title).font(.subheadline.weight(.medium))
          .fixedSize(horizontal: true, vertical: false).tapTarget()
      }.accessibilityIdentifier("auth-" + page.rawValue)
    }
  }
  private func submit() async {
    guard !busy, canSubmit else { return }
    passwordFocused = false
    busy = true
    error = ""
    defer { busy = false }
    do {
      var fields = ["email": email.trimmed, "password": password]
      if mode == 2 {
        #if CATS_DOGS_PUBLIC
        resetMailSent = false
        let _: Empty = try await store.api.call("auth/reset", "POST", ["email":email.trimmed])
        resetMailSent = true
        #else
        fields["recoveryCode"] = code.trimmed
        let result: Recovery = try await store.api.call("auth/reset", "POST", fields)
        resetCode = result.recoveryCode
        #endif
      } else {
        fields["deviceClass"] = UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone"
        if mode == 1 {
          fields["name"] = ProfileFields.normalizedName(name)
          if !avatar.isEmpty { fields["avatar"] = avatar }
          fields["termsVersion"] = communityPolicyVersion
          fields["privacyVersion"] = communityPolicyVersion
        }
        let result: AuthResult = try await store.api.call(
          mode == 1 ? "auth/register" : "auth/login", "POST", fields)
        await store.enter(result)
      }
    } catch { self.error = userMessage(error) }
  }
}
struct Field<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.subheadline.bold())
      content.padding(13).background(Color.timelineSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.timelineLine) }
    }
  }
}
extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }

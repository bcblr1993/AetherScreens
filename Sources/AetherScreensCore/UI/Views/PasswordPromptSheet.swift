import SwiftUI

/// Clean authentication modal styled with the active Aether theme tokens.
public struct PasswordPromptSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    public let deviceName: String
    public let host: String
    public let username: String?
    public let errorMessage: String?
    public let canRememberPassword: Bool
    public let requiresMacAccount: Bool
    public let onSubmit: (String, String?, Bool) -> Void
    public let onCancel: () -> Void

    @State private var password: String = ""
    @State private var accountUsername: String = ""
    @State private var saveToKeychain: Bool = true
    private enum Field { case username, password }
    @FocusState private var focusedField: Field?

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    public init(
        deviceName: String,
        host: String,
        username: String? = nil,
        errorMessage: String? = nil,
        canRememberPassword: Bool = true,
        requiresMacAccount: Bool = false,
        onSubmit: @escaping (String, String?, Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.deviceName = deviceName
        self.host = host
        self.username = username
        self.errorMessage = errorMessage
        self.canRememberPassword = canRememberPassword
        self.requiresMacAccount = requiresMacAccount
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 18) {
            headerSection

            if let err = errorMessage {
                errorBanner(err)
            }

            fieldsSection
            actionButtons
        }
        .padding(24)
        .frame(maxWidth: 420)
        #if os(macOS)
        .frame(minWidth: 376)
        #endif
        .background(tokens.stageColor)
        .onAppear {
            focusedField = requiresMacAccount ? .username : .password
        }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(tokens.ctaColor.opacity(0.14))
                    .frame(width: 52, height: 52)
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(tokens.ctaColor)
            }

            Text(AppLocalization.string("Authentication Required"))
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(tokens.inkPrimaryColor)

            Text(promptSubtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(tokens.inkMutedColor)
                .multilineTextAlignment(.center)

            Text(displayHost)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tokens.inkMutedColor.opacity(0.8))
        }
        .padding(.top, 4)
    }

    private var displayHost: String {
        var trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.count > 1 && trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        return trimmed
    }

    private var promptSubtitle: String {
        if requiresMacAccount {
            return AppLocalization.string("Enter your Mac account username and password")
        }
        if let username {
            return AppLocalization.format("Enter the Mac account password for %@", username)
        }
        return AppLocalization.format("Enter the VNC password for %@", deviceName)
    }

    private var passwordLabel: String {
        AppLocalization.string(username == nil && !requiresMacAccount ? "VNC Password" : "Mac Account Password")
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color.red)
            Text(AppLocalization.message(message))
                .font(.system(size: 12))
                .foregroundStyle(Color.red)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if requiresMacAccount {
                AetherFieldContainer(
                    label: AppLocalization.string("Mac Account Username"),
                    tokens: tokens,
                    isEmphasized: focusedField == .username
                ) {
                    TextField(AppLocalization.string("Mac Account Username"), text: $accountUsername)
                        .focused($focusedField, equals: .username)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                }
            }

            AetherFieldContainer(
                label: passwordLabel,
                tokens: tokens,
                isEmphasized: focusedField == .password
            ) {
                SecureField(passwordLabel, text: $password)
                    .focused($focusedField, equals: .password)
                    .onSubmit(submitIfValid)
            }

            if canRememberPassword {
                Toggle(AppLocalization.string("Save password in Keychain"), isOn: $saveToKeychain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
            }
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 10) {
            Button(AppLocalization.string("Cancel"), role: .cancel) {
                onCancel()
            }
            .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button(AppLocalization.string("Connect")) {
                submitIfValid()
            }
            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
            .disabled(!canSubmit)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 4)
    }

    private func submitIfValid() {
        guard canSubmit else { return }
        onSubmit(password, requiresMacAccount ? accountUsername : nil, canRememberPassword && saveToKeychain)
    }

    private var canSubmit: Bool {
        !password.isEmpty && (!requiresMacAccount || !accountUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

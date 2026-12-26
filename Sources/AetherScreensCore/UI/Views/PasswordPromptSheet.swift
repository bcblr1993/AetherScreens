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
    public let allowsOptionalMacAccount: Bool
    public let isWindowsRDP: Bool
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
        allowsOptionalMacAccount: Bool = false,
        isWindowsRDP: Bool = false,
        onSubmit: @escaping (String, String?, Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.deviceName = deviceName
        self.host = host
        self.username = username
        self.errorMessage = errorMessage
        self.canRememberPassword = canRememberPassword
        self.requiresMacAccount = requiresMacAccount
        self.allowsOptionalMacAccount = allowsOptionalMacAccount
        self.isWindowsRDP = isWindowsRDP
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        if let username, !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _accountUsername = State(initialValue: username)
        }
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
            if isWindowsRDP {
                focusedField = accountUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .username : .password
            } else if requiresMacAccount || allowsOptionalMacAccount {
                focusedField = .username
            } else {
                focusedField = .password
            }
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

    private var showsUsernameField: Bool {
        isWindowsRDP || requiresMacAccount || allowsOptionalMacAccount
    }

    private var requiresNonEmptyUsername: Bool {
        isWindowsRDP || requiresMacAccount
    }

    private var trimmedAccountUsername: String {
        accountUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var promptSubtitle: String {
        if isWindowsRDP {
            return AppLocalization.format("Enter Windows account credentials for %@", deviceName)
        }
        if requiresMacAccount || allowsOptionalMacAccount {
            return AppLocalization.string("Enter your Mac account username and password")
        }
        if let username, !username.isEmpty {
            return AppLocalization.format("Enter the Mac account password for %@", username)
        }
        return AppLocalization.format("Enter the VNC password for %@", deviceName)
    }

    private var usernameLabel: String {
        if isWindowsRDP {
            return AppLocalization.string("Username")
        }
        if allowsOptionalMacAccount {
            return AppLocalization.string("Username (Optional)")
        }
        return AppLocalization.string("Mac Account Username")
    }

    private var usernamePlaceholder: String {
        if isWindowsRDP {
            return AppLocalization.string("Username")
        }
        if allowsOptionalMacAccount {
            return AppLocalization.string("Leave blank for VNC password")
        }
        return AppLocalization.string("Mac Account Username")
    }

    private var passwordLabel: String {
        if isWindowsRDP {
            return AppLocalization.string("Password")
        }
        if !trimmedAccountUsername.isEmpty || requiresMacAccount || (username?.isEmpty == false) {
            return AppLocalization.string("Mac Account Password")
        }
        return AppLocalization.string("VNC Password")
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
            if showsUsernameField {
                AetherFieldContainer(
                    label: usernameLabel,
                    tokens: tokens,
                    isEmphasized: focusedField == .username
                ) {
                    TextField(usernamePlaceholder, text: $accountUsername)
                        .focused($focusedField, equals: .username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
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
        let submittedAccount = showsUsernameField && !trimmedAccountUsername.isEmpty ? trimmedAccountUsername : nil
        onSubmit(password, submittedAccount, canRememberPassword && saveToKeychain)
    }

    private var canSubmit: Bool {
        !password.isEmpty && (!requiresNonEmptyUsername || !trimmedAccountUsername.isEmpty)
    }
}

import SwiftUI

public struct SessionSSHPrompt: Identifiable {
    public enum Kind {
        case password
        case host(SSHHostKey, SSHHostTrustStore.Assessment)
    }
    public let id = UUID()
    public let settings: SSHConnectionSettings
    public let kind: Kind
    public var error: String?
}

struct SessionSSHSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: SessionViewModel
    let prompt: SessionSSHPrompt
    @State private var password = ""
    @State private var remember = false
    @FocusState private var isPasswordFocused: Bool

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    var body: some View {
        VStack(spacing: 18) {
            headerSection

            if let error = prompt.error {
                errorBanner(error)
            }

            serverSummaryCard

            switch prompt.kind {
            case .password:
                passwordSection
            case .host(let key, let assessment):
                hostIdentitySection(key: key, assessment: assessment)
            }

            actionButtons
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 460)
        #else
        .frame(maxWidth: 460)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .background(tokens.stageColor)
        .onAppear {
            if case .password = prompt.kind {
                isPasswordFocused = true
            }
        }
        .onDisappear { viewModel.cancelSSHPrompt(promptID: prompt.id) }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill((isHostKeyChanged ? Color.orange : tokens.ctaColor).opacity(0.14))
                    .frame(width: 50, height: 50)
                Image(systemName: headerIconName)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isHostKeyChanged ? Color.orange : tokens.ctaColor)
            }

            Text(AppLocalization.string(title))
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(tokens.inkPrimaryColor)
        }
        .padding(.top, 2)
    }

    private var isHostKeyChanged: Bool {
        if case .host(_, let assessment) = prompt.kind, case .changed = assessment {
            return true
        }
        return false
    }

    private var headerIconName: String {
        switch prompt.kind {
        case .password:
            return "terminal.fill"
        case .host(_, let assessment):
            if case .changed = assessment { return "exclamationmark.shield.fill" }
            return "checkmark.shield.fill"
        }
    }

    private var serverSummaryCard: some View {
        VStack(spacing: 8) {
            HStack {
                Text(AppLocalization.string("Server"))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                Spacer()
                Text(verbatim: "\(prompt.settings.server.host):\(prompt.settings.server.port)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(tokens.inkPrimaryColor)
            }
            Rectangle()
                .fill(tokens.panelBorderColor)
                .frame(height: 0.75)
            HStack {
                Text(AppLocalization.string("Username"))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                Spacer()
                Text(prompt.settings.username)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(tokens.inkPrimaryColor)
            }
        }
        .padding(12)
        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.8)
        )
    }

    private var passwordSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            AetherFieldContainer(
                label: AppLocalization.string("Password"),
                tokens: tokens,
                isEmphasized: isPasswordFocused
            ) {
                SecureField("••••••••", text: $password)
                    .focused($isPasswordFocused)
                    .onSubmit(submitPassword)
                    .accessibilityLabel(AppLocalization.string("Password"))
                    .accessibilityIdentifier("ssh-password")
            }

            if viewModel.canRememberPassword {
                Toggle(AppLocalization.string("Remember in Keychain"), isOn: $remember)
                    .font(.system(size: 12.5))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    #if os(macOS)
                    .toggleStyle(.checkbox)
                    #endif
            }
        }
    }

    private func hostIdentitySection(key: SSHHostKey, assessment: SSHHostTrustStore.Assessment) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if case .changed(let previous) = assessment {
                Text(AppLocalization.string("The SSH host key has changed. Verify the new fingerprint with the server administrator before continuing."))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                fingerprintCard(previous.fingerprint, title: "Previous fingerprint")
            } else {
                Text(AppLocalization.string("Verify this fingerprint before trusting the SSH server."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(tokens.inkMutedColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            fingerprintCard(key.fingerprint, title: "SHA256 fingerprint")
        }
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

    private var actionButtons: some View {
        HStack(spacing: 10) {
            Button(AppLocalization.string("Cancel"), role: .cancel) {
                viewModel.cancelSSHPrompt(promptID: prompt.id)
            }
            .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
            .keyboardShortcut(.cancelAction)

            Spacer()

            switch prompt.kind {
            case .password:
                Button(AppLocalization.string("Connect"), action: submitPassword)
                    .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                    .keyboardShortcut(.defaultAction)
            case .host:
                Button(AppLocalization.string("Trust and Connect")) {
                    viewModel.approveSSHHost(promptID: prompt.id)
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("ssh-trust-host")
            }
        }
        .padding(.top, 4)
    }

    private var title: String {
        switch prompt.kind { case .password: return "SSH Authentication"; case .host: return "SSH Server Identity" }
    }
    private func submitPassword() { viewModel.submitSSHPassword(password, remember: remember, promptID: prompt.id) }
    private func fingerprintCard(_ value: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AppLocalization.string(title))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tokens.inkMutedColor)
            Text(value)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(tokens.inkPrimaryColor)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.75)
        )
    }
}

import SwiftUI

/// A per-import identity prevents a dismissed derivation from applying to a later import.
struct EncryptedSSHKeyImport: Identifiable {
    let id = UUID()
    let data: Data

    static func request(for data: Data) throws -> Self? {
        guard data.count <= SSHPrivateKey.maximumSize else { throw SSHPrivateKey.Failure.tooLarge }
        guard let text = String(data: data, encoding: .utf8) else { throw SSHPrivateKey.Failure.invalid }
        return text.contains("-----BEGIN ENCRYPTED PRIVATE KEY-----") ? Self(data: data) : nil
    }
}

struct SSHKeyUnlockSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    let request: EncryptedSSHKeyImport
    let imported: (Data) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var passphrase = ""
    @State private var errorMessage: String?
    @State private var task: Task<Void, Never>?
    @State private var busy = false
    @State private var active = true
    @FocusState private var isPassphraseFocused: Bool

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(tokens.ctaColor.opacity(0.14))
                        .frame(width: 50, height: 50)
                    Image(systemName: "key.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(tokens.ctaColor)
                }

                Text(AppLocalization.string("Unlock Private Key"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tokens.inkPrimaryColor)

                Text(AppLocalization.string("The passphrase is used only to unlock this import. The unlocked key stays in Keychain or this session."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(tokens.inkMutedColor)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(Color.red)
                    Text(AppLocalization.message(errorMessage))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.red)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 10) {
                AetherFieldContainer(
                    label: AppLocalization.string("Private Key Passphrase"),
                    tokens: tokens,
                    isEmphasized: isPassphraseFocused
                ) {
                    SecureField("••••••••", text: $passphrase)
                        .focused($isPassphraseFocused)
                        .accessibilityLabel(AppLocalization.string("Private Key Passphrase"))
                        .accessibilityIdentifier("ssh-key-passphrase")
                        .disabled(busy)
                        .onSubmit { unlock() }
                }

                if busy {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(AppLocalization.string("Unlocking Private Key"))
                            .font(.system(size: 12))
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                }
            }

            HStack(spacing: 10) {
                Button(AppLocalization.string("Cancel"), role: .cancel) {
                    cancel()
                    dismiss()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("ssh-key-unlock-cancel")

                Spacer()

                Button(AppLocalization.string("Unlock")) {
                    unlock()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .disabled(busy)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("ssh-key-unlock")
            }
            .padding(.top, 4)
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 440)
        #else
        .frame(maxWidth: 440)
        #endif
        .background(tokens.stageColor)
        .onAppear { isPassphraseFocused = true }
        .onDisappear { cancel() }
    }

    private func cancel() {
        active = false
        task?.cancel()
        task = nil
        passphrase = ""
    }

    private func unlock() {
        guard !busy, active else { return }
        busy = true
        errorMessage = nil
        let data = request.data
        let phrase = passphrase
        task = Task { @MainActor in
            do {
                // CommonCrypto's bounded derivation is synchronous; keep it off the UI executor.
                let worker = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    let normalized = try EncryptedPKCS8PrivateKey.decrypt(data, passphrase: phrase)
                    try Task.checkCancellation()
                    return normalized
                }
                let normalized = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard active else { return }
                try imported(normalized)
                passphrase = ""
                dismiss()
            } catch {
                guard active, !Task.isCancelled else { return }
                if let failure = error as? EncryptedPKCS8PrivateKey.Failure,
                   failure == .unsupported || failure == .tooExpensive {
                    errorMessage = AppLocalization.string("This encrypted key uses an unsupported encryption profile. Use PBKDF2 and AES-CBC with an ECDSA PKCS#8 key.")
                } else {
                    errorMessage = AppLocalization.string("Could not unlock the private key. Check the passphrase and key file.")
                }
                passphrase = ""
                busy = false
                task = nil
            }
        }
    }
}

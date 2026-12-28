import SwiftUI

/// Sheet for creating, editing, reordering, and sending reusable Quick Snippets.
public struct QuickSnippetsSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject public var store: QuickSnippetStore
    public var onSendSnippet: ((QuickSnippet) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var newTitle: String = ""
    @State private var newContent: String = ""
    @State private var newAppendReturn: Bool = true
    @State private var editingSnippet: QuickSnippet?

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    @MainActor
    public init(store: QuickSnippetStore? = nil, onSendSnippet: ((QuickSnippet) -> Void)? = nil) {
        self.store = store ?? .shared
        self.onSendSnippet = onSendSnippet
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Modal Header
            HStack(spacing: 12) {
                Text(AppLocalization.string("Quick Snippets"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tokens.inkMutedColor)
                        .frame(width: 26, height: 26)
                        .background(tokens.stageColor, in: Circle())
                        .overlay(Circle().strokeBorder(tokens.panelBorderColor, lineWidth: 0.8))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string("Close"))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(tokens.panelColor)
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.8)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Editor Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text(AppLocalization.string(editingSnippet == nil ? "New Quick Snippet" : "Edit Quick Snippet"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.inkMutedColor)

                        AetherFieldContainer(
                            label: AppLocalization.string("Snippet Title"),
                            tokens: tokens,
                            isEmphasized: true
                        ) {
                            TextField(AppLocalization.string("Snippet Title (e.g. Restart Nginx)"), text: $newTitle)
                        }

                        AetherFieldContainer(
                            label: AppLocalization.string("Command or Text"),
                            tokens: tokens
                        ) {
                            TextField(AppLocalization.string("Command or Text Content"), text: $newContent)
                                .font(.system(size: 12.5, design: .monospaced))
                                .autocorrectionDisabled()
                        }

                        HStack {
                            Toggle(AppLocalization.string("Append Return (⏎) After Sending"), isOn: $newAppendReturn)
                                .font(.system(size: 12))
                                .foregroundStyle(tokens.inkPrimaryColor)
                                #if os(macOS)
                                .toggleStyle(.checkbox)
                                #endif
                            Spacer()
                            if editingSnippet != nil {
                                Button(AppLocalization.string("Cancel")) {
                                    clearForm()
                                }
                                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                            }
                            Button(AppLocalization.string(editingSnippet == nil ? "Add Snippet" : "Save")) {
                                saveForm()
                            }
                            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newContent.isEmpty)
                        }
                    }
                    .padding(14)
                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                    )

                    // Saved Snippets List
                    VStack(alignment: .leading, spacing: 8) {
                        Text(AppLocalization.string("Saved Snippets"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(tokens.inkMutedColor)

                        if store.snippets.isEmpty {
                            Text(AppLocalization.string("No saved snippets yet"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(tokens.inkMutedColor)
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                                )
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(store.snippets.enumerated()), id: \.element.id) { index, snippet in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(snippet.title)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(tokens.inkPrimaryColor)
                                                if snippet.appendReturn {
                                                    Text("⏎")
                                                        .font(.caption2.weight(.bold))
                                                        .foregroundStyle(tokens.ctaColor)
                                                        .padding(.horizontal, 5)
                                                        .padding(.vertical, 1)
                                                        .background(tokens.ctaColor.opacity(0.15), in: Capsule())
                                                }
                                            }
                                            Text(snippet.content)
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(tokens.inkMutedColor)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if let onSendSnippet {
                                            Button {
                                                onSendSnippet(snippet)
                                                dismiss()
                                            } label: {
                                                Image(systemName: "paperplane.fill")
                                            }
                                            .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                                            .help(AppLocalization.string("Send"))
                                            .accessibilityLabel(AppLocalization.string("Send"))
                                        }
                                        Button {
                                            editingSnippet = snippet
                                            newTitle = snippet.title
                                            newContent = snippet.content
                                            newAppendReturn = snippet.appendReturn
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(tokens.inkMutedColor)
                                                .frame(width: 28, height: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help(AppLocalization.string("Edit"))
                                        .accessibilityLabel(AppLocalization.string("Edit"))

                                        Button(role: .destructive) {
                                            if editingSnippet?.id == snippet.id { clearForm() }
                                            store.remove(id: snippet.id)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(Color.red.opacity(0.85))
                                                .frame(width: 28, height: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help(AppLocalization.string("Delete"))
                                        .accessibilityLabel(AppLocalization.string("Delete"))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    if index < store.snippets.count - 1 {
                                        Rectangle()
                                            .fill(tokens.panelBorderColor)
                                            .frame(height: 0.75)
                                            .padding(.leading, 14)
                                    }
                                }
                            }
                            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                            )
                        }
                    }
                }
                .padding(20)
            }

            // Unified Footer
            HStack(spacing: 10) {
                Button(AppLocalization.string("Reset Defaults")) {
                    clearForm()
                    store.resetToDefaults()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))

                Spacer()

                Button(AppLocalization.string("Done")) {
                    dismiss()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(tokens.panelColor)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.8)
            }
        }
        .background(tokens.stageColor)
        .environment(\.locale, languageSettings.locale)
        #if os(macOS)
        .frame(width: 520, height: 520)
        #endif
    }

    private func saveForm() {
        let trimmedTitle = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !newContent.isEmpty else { return }
        if let editing = editingSnippet {
            store.update(QuickSnippet(id: editing.id, title: trimmedTitle, content: newContent, appendReturn: newAppendReturn))
        } else {
            store.add(QuickSnippet(title: trimmedTitle, content: newContent, appendReturn: newAppendReturn))
        }
        clearForm()
    }

    private func clearForm() {
        editingSnippet = nil
        newTitle = ""
        newContent = ""
        newAppendReturn = true
    }
}

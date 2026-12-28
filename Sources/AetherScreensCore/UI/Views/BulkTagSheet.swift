import SwiftUI

/// Sheet for assigning or removing a tag across multiple saved computers at once.
public struct BulkTagSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var tagText: String = ""
    @State private var selectedIDs: Set<UUID> = []

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    public init(viewModel: DeviceListViewModel) {
        self.viewModel = viewModel
    }

    private var trimmedTag: String {
        tagText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Modal Header
            HStack(spacing: 12) {
                Text(AppLocalization.string("Bulk Tag Computers"))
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

            // Body
            VStack(alignment: .leading, spacing: 14) {
                AetherFieldContainer(
                    label: AppLocalization.string("Tag"),
                    tokens: tokens,
                    isEmphasized: true
                ) {
                    TextField(AppLocalization.string("Tag Name (e.g. Prod, Lab)"), text: $tagText)
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        #endif
                }

                if !viewModel.allTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(viewModel.allTags, id: \.self) { existing in
                                let isSelected = trimmedTag == existing
                                Button {
                                    tagText = existing
                                } label: {
                                    Text(existing)
                                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? .white : tokens.inkPrimaryColor)
                                        .padding(.horizontal, 10)
                                        .frame(height: 26)
                                        .background(isSelected ? tokens.ctaColor : tokens.chipColor, in: Capsule())
                                        .overlay(
                                            Capsule().strokeBorder(isSelected ? Color.clear : tokens.chipBorderColor, lineWidth: 0.8)
                                        )
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack {
                    Text(AppLocalization.string("Computers"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tokens.inkMutedColor)
                    Spacer()
                    if !viewModel.devices.isEmpty {
                        Button(AppLocalization.string("Select All")) {
                            selectedIDs = Set(viewModel.devices.map(\.id))
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(tokens.ctaColor)

                        Text("·")
                            .font(.system(size: 11.5))
                            .foregroundStyle(tokens.inkMutedColor)

                        Button(AppLocalization.string("Clear Selection")) {
                            selectedIDs.removeAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(selectedIDs.isEmpty ? tokens.inkMutedColor.opacity(0.5) : tokens.inkMutedColor)
                        .disabled(selectedIDs.isEmpty)
                    }
                }

                if viewModel.devices.isEmpty {
                    Text(AppLocalization.string("No computers here yet"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(tokens.inkMutedColor)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(viewModel.devices.enumerated()), id: \.element.id) { index, device in
                                Toggle(isOn: Binding(
                                    get: { selectedIDs.contains(device.id) },
                                    set: { isOn in
                                        if isOn { selectedIDs.insert(device.id) }
                                        else { selectedIDs.remove(device.id) }
                                    }
                                )) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(device.name)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(tokens.inkPrimaryColor)
                                                .lineLimit(1)
                                            if !device.tags.isEmpty {
                                                Text(device.tags.joined(separator: ", "))
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(tokens.inkMutedColor)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                    }
                                }
                                #if os(macOS)
                                .toggleStyle(.checkbox)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                if index < viewModel.devices.count - 1 {
                                    Rectangle()
                                        .fill(tokens.panelBorderColor)
                                        .frame(height: 0.75)
                                        .padding(.leading, 12)
                                }
                            }
                        }
                    }
                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                    )
                }
            }
            .padding(20)
            .frame(maxHeight: .infinity, alignment: .top)

            // Unified Footer
            HStack(spacing: 10) {
                Button(AppLocalization.string("Assign Tag")) {
                    let count = viewModel.assignTag(trimmedTag, toDeviceIDs: selectedIDs)
                    viewModel.statusNotice = AppLocalization.format("Updated tags on %d computer(s)", count)
                    dismiss()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .disabled(trimmedTag.isEmpty || selectedIDs.isEmpty)

                Button(AppLocalization.string("Remove Tag"), role: .destructive) {
                    let count = viewModel.removeTag(trimmedTag, fromDeviceIDs: selectedIDs)
                    viewModel.statusNotice = AppLocalization.format("Updated tags on %d computer(s)", count)
                    dismiss()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .disabled(trimmedTag.isEmpty || selectedIDs.isEmpty)

                Spacer()

                Button(AppLocalization.string("Done")) {
                    dismiss()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.cancelAction)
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
        .frame(width: 480, height: 480)
        #endif
    }
}

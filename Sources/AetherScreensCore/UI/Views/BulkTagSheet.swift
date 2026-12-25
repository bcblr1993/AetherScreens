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
        NavigationStack {
            Form {
                Section(header: Text(AppLocalization.string("Tag"))) {
                    TextField(AppLocalization.string("Tag Name (e.g. Prod, Lab)"), text: $tagText)
                        .autocorrectionDisabled()
                        #if canImport(UIKit)
                        .textInputAutocapitalization(.never)
                        #endif

                    if !viewModel.allTags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(viewModel.allTags, id: \.self) { existing in
                                    Button(existing) {
                                        tagText = existing
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Section(header: Text(AppLocalization.string("Computers"))) {
                    if viewModel.devices.isEmpty {
                        Text(AppLocalization.string("No computers here yet"))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Button(AppLocalization.string("Select All")) {
                                selectedIDs = Set(viewModel.devices.map(\.id))
                            }
                            .buttonStyle(.borderless)
                            Spacer()
                            Button(AppLocalization.string("Clear Selection")) {
                                selectedIDs.removeAll()
                            }
                            .buttonStyle(.borderless)
                            .disabled(selectedIDs.isEmpty)
                        }

                        ForEach(viewModel.devices) { device in
                            Toggle(isOn: Binding(
                                get: { selectedIDs.contains(device.id) },
                                set: { isOn in
                                    if isOn { selectedIDs.insert(device.id) }
                                    else { selectedIDs.remove(device.id) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.subheadline.weight(.medium))
                                    if !device.tags.isEmpty {
                                        Text(device.tags.joined(separator: ", "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    HStack(spacing: 12) {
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
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(AppLocalization.string("Bulk Tag Computers"))
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(AppLocalization.string("Done")) {
                        dismiss()
                    }
                }
            }
        }
        .environment(\.locale, languageSettings.locale)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 440)
        #endif
    }
}

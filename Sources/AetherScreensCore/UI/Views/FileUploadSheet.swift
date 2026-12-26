import SwiftUI
import UniformTypeIdentifiers

struct FileUploadSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectingFile = false
    @State private var selectedURLs: [URL]
    @State private var destination = "~/Desktop"
    @FocusState private var destinationFocused: Bool
    @State private var isTargetedForDrop = false

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    init(viewModel: SessionViewModel, initialURL: URL? = nil) {
        self.viewModel = viewModel
        _selectedURLs = State(initialValue: initialURL.map { [$0] } ?? [])
    }

    init(viewModel: SessionViewModel, initialURLs: [URL]) {
        self.viewModel = viewModel
        _selectedURLs = State(initialValue: initialURLs.filter(\.isFileURL))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerView
                filePickerCard

                if viewModel.isRDP {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "window.casement")
                                .foregroundStyle(tokens.ctaColor)
                            Text(AppLocalization.string("Windows File Transfer"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(tokens.inkPrimaryColor)
                        }
                        Text(AppLocalization.string("Selected files will be directly transferred to the active Windows window or Desktop."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
                    )
                } else {
                    AetherFieldContainer(
                        label: AppLocalization.string("Remote Folder"),
                        tokens: tokens,
                        isEmphasized: destinationFocused
                    ) {
                        TextField(AppLocalization.string("Remote Folder"), text: $destination)
                            .focused($destinationFocused)
                            #if canImport(UIKit)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            #endif
                            .onSubmit { destinationFocused = false }
                            .accessibilityIdentifier("file-upload-destination")
                            .disabled(viewModel.isPreparingFileUpload)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(AppLocalization.string("Common Locations"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.inkMutedColor)
                            Spacer()
                            let recents = FileTransferHistoryStore.shared.recentUploadDestinations
                            if !recents.isEmpty {
                                Menu {
                                    ForEach(recents, id: \.self) { recent in
                                        Button(recent) { destination = recent }
                                    }
                                } label: {
                                    Label(AppLocalization.string("Recent"), systemImage: "clock")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.inkMutedColor)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .accessibilityIdentifier("file-upload-recent-menu")
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(FileTransferPresetLocation.standardPresets) { preset in
                                    let isSelected = destination == preset.path
                                    Button {
                                        destination = preset.path
                                    } label: {
                                        Label(AppLocalization.string(preset.titleKey), systemImage: preset.systemIcon)
                                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? .white : tokens.inkPrimaryColor)
                                            .padding(.horizontal, 10)
                                            .frame(height: 28)
                                            .background(isSelected ? tokens.ctaColor : tokens.chipColor, in: Capsule())
                                            .overlay(
                                                Capsule().strokeBorder(isSelected ? Color.clear : tokens.chipBorderColor, lineWidth: 0.8)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("file-upload-preset-\(preset.id)")
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLocalization.string("Use an existing remote folder. Same-name files may be saved under a new name. Stopping may leave partial files."))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkMutedColor)
                        Text(AppLocalization.string("Up to 1 GB and 1,024 items per transfer. Symbolic links are not supported."))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkMutedColor.opacity(0.85))
                    }
                }

                if viewModel.isPreparingFileUpload {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(AppLocalization.string("Preparing Files…"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(tokens.inkMutedColor)
                    }
                }

                if let notice = viewModel.fileUploadNotice {
                    Text(notice)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("file-upload-error")
                }
            }
            .padding(22)
            .frame(maxWidth: 500, alignment: .leading)
        }
        .background(tokens.stageColor)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(tokens.panelColor)
                .overlay(alignment: .top) {
                    Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
                }
        }
        #if os(macOS)
        .frame(width: 500, height: 468)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(viewModel.isPreparingFileUpload)
        .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                selectedURLs = urls.filter(\.isFileURL)
                viewModel.fileUploadNotice = nil
            case .failure:
                viewModel.fileUploadNotice = AppLocalization.string("Could not open the file picker.")
            }
        }
        .dropDestination(for: URL.self, action: { urls, _ in
            let valid = urls.filter(\.isFileURL)
            guard !valid.isEmpty else { return false }
            selectedURLs = valid
            viewModel.fileUploadNotice = nil
            return true
        }, isTargeted: { targeted in
            isTargetedForDrop = targeted
        })
    }

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tokens.ctaColor.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: "arrow.up.doc.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tokens.ctaColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(AppLocalization.string("Send File or Folder"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Text(viewModel.device.name)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
            }
        }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                cancelButton
                sendButton
            }
            VStack(alignment: .trailing, spacing: 8) {
                sendButton
                cancelButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var cancelButton: some View {
        Button {
            if viewModel.isPreparingFileUpload { viewModel.stopFileTransfers() }
            dismiss()
        } label: {
            actionTitle("Cancel")
        }
        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("file-upload-cancel")
    }

    private var sendButton: some View {
        Button {
            guard !selectedURLs.isEmpty else { return }
            destinationFocused = false
            if viewModel.isRDP {
                viewModel.transferDroppedFilesToRDP(urls: selectedURLs)
                dismiss()
            } else {
                FileTransferHistoryStore.shared.recordUploadDestination(destination)
                viewModel.beginFileUploads(urls: selectedURLs, destination: destination) { dismiss() }
            }
        } label: {
            actionTitle(viewModel.isRDP ? "Send to Windows" : "Send")
        }
        .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("file-upload-send")
        .disabled(selectedURLs.isEmpty || !viewModel.canStartFileUpload)
    }

    @ViewBuilder
    private func actionTitle(_ key: String) -> some View {
        Text(AppLocalization.string(key))
            .fixedSize(horizontal: true, vertical: false)
    }

    private var filePickerCard: some View {
        Button { selectingFile = true } label: {
            HStack(spacing: 12) {
                fileIcon
                fileTextContent
                Spacer()
                if !selectedURLs.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(tokens.ctaColor)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay(cardBorder)
        }
        .buttonStyle(.plain)
        .disabled(viewModel.isPreparingFileUpload)
        .accessibilityIdentifier("file-upload-select")
    }

    private var fileIcon: some View {
        let hasFile = !selectedURLs.isEmpty
        return Image(systemName: hasFile ? (selectedURLs.count > 1 ? "doc.on.doc.fill" : "doc.fill") : "doc.badge.plus")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(hasFile ? tokens.ctaColor : tokens.inkMutedColor)
    }

    private var fileTextContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(selectionTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tokens.inkPrimaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(!selectedURLs.isEmpty
                 ? AppLocalization.string("Click to choose another file")
                 : AppLocalization.string("Drop files here or click to browse"))
                .font(.system(size: 11.5))
                .foregroundStyle(tokens.inkMutedColor)
        }
    }

    private var selectionTitle: String {
        if selectedURLs.isEmpty {
            return AppLocalization.string("Choose File or Folder")
        }
        if selectedURLs.count == 1 {
            return selectedURLs[0].lastPathComponent
        }
        return AppLocalization.format("%d items selected", selectedURLs.count)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isTargetedForDrop ? tokens.ctaColor.opacity(0.12) : tokens.panelColor)
    }

    private var cardBorder: some View {
        let dashPattern: [CGFloat] = selectedURLs.isEmpty ? [6, 4] : []
        let strokeColor: Color = isTargetedForDrop ? tokens.ctaColor : tokens.panelBorderColor
        let strokeWidth: CGFloat = isTargetedForDrop ? 1.8 : 1
        return RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(strokeColor, style: StrokeStyle(lineWidth: strokeWidth, dash: dashPattern))
    }
}

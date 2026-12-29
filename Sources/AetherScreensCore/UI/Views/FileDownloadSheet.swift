import SwiftUI
import UniformTypeIdentifiers

struct FileDownloadSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var remotePath = ""
    @State private var destination: URL?
    @State private var selectingFolder = false
    #if !os(macOS)
    @State private var sharingURLs: [URL] = []
    @State private var showingShareSheet = false
    #endif
    @FocusState private var pathFocused: Bool

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    init(viewModel: SessionViewModel) {
        self.viewModel = viewModel
        #if os(macOS)
        let defaultDest = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        #else
        let defaultDest = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        #endif
        _destination = State(initialValue: defaultDest)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerView

                if viewModel.isRDP {
                    rdpReceiveSection
                } else {
                    if !viewModel.pendingRemoteClipboardFileNames.isEmpty {
                        pendingRemoteClipboardBanner
                    }
                    AetherFieldContainer(
                        label: AppLocalization.string("Remote File or Folder"),
                        tokens: tokens,
                        isEmphasized: pathFocused
                    ) {
                        TextField(AppLocalization.string("Remote File or Folder"), text: $remotePath)
                            .focused($pathFocused)
                            #if canImport(UIKit)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            #endif
                            .onSubmit { pathFocused = false }
                            .accessibilityIdentifier("file-download-source")
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(AppLocalization.string("Quick Path Prefixes"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(tokens.inkMutedColor)
                            Spacer()
                            let recents = FileTransferHistoryStore.shared.recentDownloadPaths
                            if !recents.isEmpty {
                                Menu {
                                    ForEach(recents, id: \.self) { recent in
                                        Button(recent) {
                                            remotePath = recent
                                            pathFocused = false
                                        }
                                    }
                                } label: {
                                    Label(AppLocalization.string("Recent"), systemImage: "clock")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.inkMutedColor)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .accessibilityIdentifier("file-download-recent-menu")
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(FileTransferPresetLocation.standardPresets) { preset in
                                    let isSelected = remotePath.hasPrefix(preset.path)
                                    Button {
                                        remotePath = preset.path.hasSuffix("/") ? preset.path : "\(preset.path)/"
                                        pathFocused = true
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
                                    .accessibilityIdentifier("file-download-preset-\(preset.id)")
                                }
                            }
                        }
                    }

                    folderPickerCard

                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppLocalization.string("Choose an existing local folder. Existing files are never replaced; choose another folder if a name already exists."))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkMutedColor)
                        Text(AppLocalization.string("Up to 1 GB and 1,024 items per transfer. Symbolic links are not supported."))
                            .font(.system(size: 11))
                            .foregroundStyle(tokens.inkMutedColor.opacity(0.85))
                    }

                    if let notice = viewModel.fileDownloadNotice {
                        Text(notice)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("file-download-error")
                    }
                }
            }
            .padding(22)
        }
        .background(tokens.stageColor)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                if viewModel.isRDP {
                    HStack {
                        Spacer()
                        Button { dismiss() } label: { actionTitle("Done") }
                            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { Spacer(minLength: 0); cancelButton; receiveButton }
                        VStack(alignment: .trailing, spacing: 8) { receiveButton; cancelButton }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(tokens.panelColor)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        #if os(macOS)
        .frame(width: 500, height: 420)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): destination = urls.first; viewModel.fileDownloadNotice = nil
            case .failure: viewModel.fileDownloadNotice = AppLocalization.string("Could not open the file picker.")
            }
        }
        #if !os(macOS)
        .sheet(isPresented: $showingShareSheet) {
            DownloadedFileShareSheet(urls: sharingURLs)
        }
        #endif
    }

    private var headerView: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tokens.ctaColor.opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tokens.ctaColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(AppLocalization.string("Receive File or Folder"))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Text(viewModel.device.name)
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
            }
        }
    }

    private var pendingRemoteClipboardBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tokens.ctaColor)
            VStack(alignment: .leading, spacing: 2) {
                let title = viewModel.pendingRemoteClipboardFileNames.count == 1
                    ? AppLocalization.format("Download Copied Remote File (%@)", viewModel.pendingRemoteClipboardFileNames[0])
                    : AppLocalization.format("Download Copied Remote Files (%d)", viewModel.pendingRemoteClipboardFileNames.count)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                _ = viewModel.pullRemoteClipboardFilesToLocal()
            } label: {
                #if os(macOS)
                Text(AppLocalization.string("Download to Mac"))
                #else
                Text(AppLocalization.string("Download"))
                #endif
            }
            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
            .disabled(!viewModel.canPullRemoteClipboardFiles)
        }
        .padding(12)
        .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
        )
    }

    private var rdpReceiveSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(AppLocalization.string("Receive Files from Windows"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Text(AppLocalization.string("Copy a file in Windows (Ctrl+C), then click Download to Mac below. Remote file copies stay inside Windows by default and never auto-download unless requested."))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                HStack(spacing: 8) {
                    if !viewModel.pendingRemoteClipboardFileNames.isEmpty {
                        Button {
                            _ = viewModel.pullRemoteClipboardFilesToLocal()
                        } label: {
                            let label = viewModel.pendingRemoteClipboardFileNames.count == 1
                                ? AppLocalization.format("Download Copied Remote File (%@)", viewModel.pendingRemoteClipboardFileNames[0])
                                : AppLocalization.format("Download Copied Remote Files (%d)", viewModel.pendingRemoteClipboardFileNames.count)
                            Label(label, systemImage: "icloud.and.arrow.down")
                        }
                        .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                        .disabled(!viewModel.canPullRemoteClipboardFiles)
                    } else {
                        Button {
                            viewModel.sendCommandShortcut("c")
                        } label: {
                            Label(AppLocalization.string("Copy Selected Files in Windows"), systemImage: "doc.on.doc")
                        }
                        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
            )

            HStack {
                Text(AppLocalization.string("Received Files"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(tokens.inkPrimaryColor)
                Spacer()
                #if canImport(AppKit)
                Button {
                    viewModel.revealDownloadedFiles()
                } label: {
                    Label(AppLocalization.string("Show in Finder"), systemImage: "folder")
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                #else
                if !viewModel.downloadedRemoteFiles.isEmpty {
                    Button {
                        sharingURLs = viewModel.downloadedRemoteFiles
                        showingShareSheet = true
                    } label: {
                        Label(AppLocalization.string("Share"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                }
                #endif
            }

            if viewModel.downloadedRemoteFiles.isEmpty {
                Text(AppLocalization.string("No files received yet in this session."))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
            } else {
                ForEach(viewModel.downloadedRemoteFiles, id: \.self) { url in
                    HStack(spacing: 10) {
                        Image(systemName: "doc.fill")
                            .foregroundStyle(tokens.ctaColor)
                        Text(url.lastPathComponent)
                            .font(.system(size: 12.5))
                            .foregroundStyle(tokens.inkPrimaryColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            #if canImport(AppKit)
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                            #else
                            sharingURLs = [url]
                            showingShareSheet = true
                            #endif
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(tokens.inkMutedColor)
                                .frame(minWidth: 32, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        #if canImport(AppKit)
                        .accessibilityLabel(AppLocalization.string("Show in Finder"))
                        #else
                        .accessibilityLabel(AppLocalization.string("Share"))
                        #endif
                    }
                    .padding(10)
                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.8)
                    )
                    #if canImport(AppKit)
                    .draggable(url)
                    #endif
                }
            }
        }
    }

    private var cancelButton: some View {
        Button { dismiss() } label: { actionTitle("Cancel") }
            .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("file-download-cancel")
    }

    private var receiveButton: some View {
        Button {
            guard let destination else { return }
            pathFocused = false
            FileTransferHistoryStore.shared.recordDownloadPath(remotePath)
            viewModel.beginFileDownload(remotePath: remotePath, destination: destination) { dismiss() }
        } label: { actionTitle("Receive") }
            .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("file-download-start")
            .disabled(destination == nil || remotePath.isEmpty || !viewModel.canStartFileDownload)
    }

    @ViewBuilder
    private func actionTitle(_ key: String) -> some View {
        Text(AppLocalization.string(key))
            .fixedSize(horizontal: true, vertical: false)
    }

    private var folderPickerCard: some View {
        Button { selectingFolder = true } label: {
            HStack(spacing: 12) {
                folderIcon
                folderTextContent
                Spacer()
                if destination != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(tokens.ctaColor)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tokens.panelBorderColor, lineWidth: 0.9)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("file-download-select")
    }

    private var folderIcon: some View {
        let hasFolder = destination != nil
        return Image(systemName: "folder.fill")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(hasFolder ? tokens.ctaColor : tokens.inkMutedColor)
    }

    private var folderTextContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(destination?.lastPathComponent ?? AppLocalization.string("Choose Save Folder"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tokens.inkPrimaryColor)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(destination?.path ?? AppLocalization.string("Select destination on local device"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(tokens.inkMutedColor)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

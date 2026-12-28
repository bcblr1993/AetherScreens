import SwiftUI

/// Streamlined "3-Second Manual Add Machine" sheet with unified dynamic theme surface,
/// 4 core field rows, automatic `host:port` splitting, and smooth collapsible Advanced Options.
public struct AddDeviceSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var host: String = ""
    @FocusState private var hostFocused: Bool
    @State private var portString: String = "3389"
    @State private var deviceType: RemoteDevice.DeviceType = .windows
    @State private var remoteProtocol: RemoteDevice.RemoteProtocol = .rdp
    @State private var password: String = ""
    @State private var username: String = ""
    @State private var macAddress: String = ""
    @State private var wakeBeforeConnect: Bool = false
    @State private var isFavorite = false
    @State private var tagsString = ""
    @State private var notes = ""
    @State private var curtainOnConnect = false
    @State private var curtainMessage = ""
    @State private var desktopResolution = "1920x1080"
    @State private var customWidth = "1920"
    @State private var customHeight = "1080"
    @State private var remoteAudioEnabled = true
    @State private var autoFitResolution = true
    @State private var sharedDirectoryPath = ""
    @State private var sharedDirectoryReadOnly = false
    @State private var defaultObserveOnly = false
    @State private var scalingOverride: ComputerScalingOverride = .appDefault
    @State private var saveComputer = false
    @State private var showAdvancedOptions = false
    @State private var sshDraft = SSHConnectionDraft()
    @State private var saveError: String?
    @State private var probeStatusText: String?
    @State private var probeSucceeded: Bool = false
    @State private var isProbing: Bool = false

    private let onQuickConnect: ((ConnectionRequest, Bool) throws -> Void)?

    public init(viewModel: DeviceListViewModel) {
        self.viewModel = viewModel
        self.onQuickConnect = nil
    }

    public init(
        viewModel: DeviceListViewModel,
        initialHost: String = "",
        initialPort: String = "",
        initialProtocol: RemoteDevice.RemoteProtocol? = nil,
        onQuickConnect: @escaping (ConnectionRequest, Bool) throws -> Void
    ) {
        self.viewModel = viewModel
        self.onQuickConnect = onQuickConnect
        let trimmedHost = initialHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            _host = State(initialValue: trimmedHost)
        }
        let resolvedProto = initialProtocol ?? .rfb
        _remoteProtocol = State(initialValue: resolvedProto)
        _deviceType = State(initialValue: resolvedProto == .rdp ? .windows : .mac)
        if !initialPort.isEmpty {
            _portString = State(initialValue: initialPort)
        } else {
            _portString = State(initialValue: resolvedProto == .rdp ? "3389" : "5900")
        }
    }

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    private var isQuickConnect: Bool { onQuickConnect != nil }
    private var includesSavedDetails: Bool { !isQuickConnect || saveComputer }

    private var request: ConnectionRequest? {
        guard sshDraft.isValid else { return nil }
        let tags = tagsString
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let dims = RDPResolutionPickerSection.resolvedDimensions(
            selection: desktopResolution,
            customWidth: customWidth,
            customHeight: customHeight
        )
        let dw = remoteProtocol == .rdp ? dims.width : nil
        let dh = remoteProtocol == .rdp ? dims.height : nil
        let audio = remoteProtocol == .rdp ? remoteAudioEnabled : nil
        let autoFit = remoteProtocol == .rdp ? autoFitResolution : nil
        let sharedDir = remoteProtocol == .rdp ? sharedDirectoryPath : nil
        return ConnectionRequest(
            host: host,
            port: portString,
            name: includesSavedDetails ? name : "",
            username: username,
            password: password,
            type: deviceType,
            remoteProtocol: remoteProtocol,
            macAddress: includesSavedDetails ? macAddress : "",
            ssh: sshDraft.settings,
            sshPassword: sshDraft.passwordToSave ?? "",
            sshPrivateKey: sshDraft.privateKeyToSave,
            isFavorite: isFavorite,
            tags: tags,
            desktopWidth: dw,
            desktopHeight: dh,
            remoteAudioEnabled: audio,
            autoFitResolution: autoFit,
            wakeBeforeConnect: wakeBeforeConnect,
            sharedDirectoryPath: sharedDir,
            sharedDirectoryReadOnly: remoteProtocol == .rdp ? sharedDirectoryReadOnly : nil,
            notes: includesSavedDetails ? notes : nil,
            curtainOnConnect: (includesSavedDetails && remoteProtocol == .rfb && curtainOnConnect) ? true : nil,
            curtainMessage: (includesSavedDetails && remoteProtocol == .rfb && curtainOnConnect) ? curtainMessage : nil,
            defaultObserveOnly: includesSavedDetails && defaultObserveOnly ? true : nil,
            defaultScalingMode: includesSavedDetails ? scalingOverride.scalingMode : nil
        )
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Modal Header
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(AppLocalization.string(isQuickConnect ? "Quick Connect" : "Add Computer"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                    Text(AppLocalization.string(
                        isQuickConnect
                            ? "Enter an IP or hostname to connect immediately; advanced tunnel and display options are tucked below."
                            : "Enter an IP or hostname; advanced tunnel and display options are tucked below."
                    ))
                        .font(.system(size: 11.5))
                        .foregroundStyle(tokens.inkMutedColor)
                        .lineLimit(1)
                }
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

            // Streamlined Body
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Sliding Frosted Protocol Switcher
                    VStack(alignment: .leading, spacing: 6) {
                        Text(AppLocalization.string("Protocol"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(tokens.inkMutedColor)
                        AetherSlidingSegmentedPicker(
                            options: [RemoteDevice.RemoteProtocol.rdp, RemoteDevice.RemoteProtocol.rfb],
                            selection: $remoteProtocol,
                            tokens: tokens
                        ) { proto in
                            proto == .rdp
                                ? AppLocalization.string("Windows (RDP)")
                                : AppLocalization.string("macOS / Linux (VNC)")
                        }
                        .accessibilityIdentifier("protocol-picker")
                    }
                    .onChange(of: remoteProtocol) { _, newProto in
                        probeStatusText = nil
                        if newProto == .rdp {
                            if portString == "5900" || portString.isEmpty { portString = "3389" }
                            if deviceType == .mac { deviceType = .windows }
                        } else {
                            if portString == "3389" || portString.isEmpty { portString = "5900" }
                            if deviceType == .windows { deviceType = .mac }
                        }
                    }

                    // 2. Host / IP + Port (Kept as first two TextFields for UI automation & speed)
                    HStack(alignment: .top, spacing: 10) {
                        AetherFieldContainer(
                            label: AppLocalization.string("Host IP or Domain") + " *",
                            tokens: tokens,
                            isEmphasized: true
                        ) {
                            TextField("192.0.2.10", text: $host)
                                .focused($hostFocused)
                                .font(.system(size: 13, design: .monospaced))
                                .monospacedDigit()
                                .autocorrectionDisabled()
                                #if canImport(UIKit)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                #endif
                                .onChange(of: host) { _, newVal in
                                    probeStatusText = nil
                                    if let split = AetherHostPortParser.splitIfExplicitPort(newVal) {
                                        host = split.host
                                        portString = split.port
                                        if let suggested = split.suggestedProtocol {
                                            remoteProtocol = suggested
                                        }
                                    }
                                }
                        }

                        AetherFieldContainer(
                            label: AppLocalization.string("Port"),
                            tokens: tokens
                        ) {
                            PortTextField(text: $portString)
                                .font(.system(size: 13, design: .monospaced))
                                .monospacedDigit()
                                .onChange(of: portString) { _, newPort in
                                    probeStatusText = nil
                                    if newPort == "3389" && remoteProtocol == .rfb {
                                        remoteProtocol = .rdp
                                        if deviceType == .mac { deviceType = .windows }
                                    } else if newPort == "5900" && remoteProtocol == .rdp {
                                        remoteProtocol = .rfb
                                        if deviceType == .windows { deviceType = .mac }
                                    }
                                }
                        }
                        .frame(width: 104)
                    }

                    // 3. Optional Display Name & Tag Group
                    if includesSavedDetails {
                        HStack(alignment: .top, spacing: 10) {
                            AetherFieldContainer(
                                label: AppLocalization.string("Display Name (Optional)"),
                                tokens: tokens
                            ) {
                                TextField(AppLocalization.string("Defaults to IP if blank"), text: $name)
                            }

                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 4) {
                                    Text(AppLocalization.string("Tag Group (Optional)"))
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(tokens.inkMutedColor)
                                    Spacer()
                                    if !viewModel.allTags.isEmpty {
                                        Menu {
                                            ForEach(viewModel.allTags, id: \.self) { existingTag in
                                                Button(existingTag) {
                                                    tagsString = existingTag
                                                }
                                            }
                                        } label: {
                                            Image(systemName: "folder")
                                                .font(.system(size: 11))
                                                .foregroundStyle(tokens.ctaColor)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                    }
                                }
                                TextField(AppLocalization.string("e.g. Work, Lab"), text: $tagsString)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 13))
                                    .foregroundStyle(tokens.inkPrimaryColor)
                                    .autocorrectionDisabled()
                                    .padding(.horizontal, 10)
                                    .frame(height: 32)
                                    .background(tokens.panelColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.9)
                                    )
                                    .accessibilityIdentifier("add-tags-input")
                            }
                        }
                    }

                    // 4. Optional Username & Password
                    HStack(alignment: .top, spacing: 10) {
                        AetherFieldContainer(
                            label: AppLocalization.string("Username (Optional)"),
                            tokens: tokens
                        ) {
                            TextField(AppLocalization.string("Ask on connect if blank"), text: $username)
                                .autocorrectionDisabled()
                                #if canImport(UIKit)
                                .textInputAutocapitalization(.never)
                                #endif
                        }

                        AetherFieldContainer(
                            label: AppLocalization.string("Password (Optional)"),
                            tokens: tokens
                        ) {
                            SecureField(AppLocalization.string("Stored in Keychain"), text: $password)
                        }
                    }

                    if isQuickConnect {
                        Toggle(AppLocalization.string("Save Computer"), isOn: $saveComputer)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(tokens.inkPrimaryColor)
                            .padding(.top, 2)
                    }

                    if let saveError {
                        Text(saveError)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }

                    // 5. Collapsible Advanced Options Accordion
                    VStack(alignment: .leading, spacing: 10) {
                        Divider().overlay(tokens.panelBorderColor)

                        Button {
                            if reduceMotion {
                                showAdvancedOptions.toggle()
                            } else {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                    showAdvancedOptions.toggle()
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showAdvancedOptions ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .frame(width: 12)
                                Text(AppLocalization.string("Advanced Options (SSH Tunnel, Resolution, Audio, WOL)"))
                                    .font(.system(size: 12, weight: .medium))
                                Spacer()
                            }
                            .foregroundStyle(tokens.inkMutedColor)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("toggle-advanced-options")

                        if showAdvancedOptions {
                            advancedOptionsPanel
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .padding(20)
            }

            // Unified 32pt Capsule Footer
            HStack(spacing: 10) {
                Button {
                    runQuickProbe()
                } label: {
                    HStack(spacing: 5) {
                        if isProbing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: probeSucceeded ? "checkmark.circle.fill" : "bolt.horizontal")
                                .font(.system(size: 11.5))
                                .foregroundStyle(probeSucceeded ? Color(red: 0.19, green: 0.82, blue: 0.35) : tokens.inkPrimaryColor)
                        }
                        Text(probeStatusText ?? AppLocalization.string("Test Connection"))
                            .monospacedDigit()
                    }
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (UInt16(portString) ?? 0) == 0 || isProbing)

                Spacer()

                Button(AppLocalization.string("Cancel")) {
                    dismiss()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.cancelAction)

                Button(AppLocalization.string(isQuickConnect ? "Connect" : "Save")) {
                    submit()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .disabled(request == nil)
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
        #if os(macOS)
        .frame(width: 500, height: 536)
        #endif
        .onAppear {
            hostFocused = true
        }
    }

    private var advancedOptionsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if includesSavedDetails {
                HStack {
                    Text(AppLocalization.string("Device Type"))
                        .font(.system(size: 12))
                        .foregroundStyle(tokens.inkMutedColor)
                    Spacer()
                    Picker(AppLocalization.string("Device Type"), selection: $deviceType) {
                        ForEach(RemoteDevice.DeviceType.allCases, id: \.self) { type in
                            Text(AppLocalization.string(type.rawValue)).tag(type)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 180)
                }
            }

            if remoteProtocol == .rdp {
                Toggle(AppLocalization.string("Auto-Fit Resolution"), isOn: $autoFitResolution)
                    .font(.system(size: 12))
                if !autoFitResolution {
                    RDPResolutionPickerSection(
                        selection: $desktopResolution,
                        customWidth: $customWidth,
                        customHeight: $customHeight
                    )
                    .font(.system(size: 12))
                }
                Toggle(AppLocalization.string("Remote Audio Playback"), isOn: $remoteAudioEnabled)
                    .font(.system(size: 12))
                RDPSharedFolderFields(
                    sharedDirectoryPath: $sharedDirectoryPath,
                    sharedDirectoryReadOnly: $sharedDirectoryReadOnly
                )
                .font(.system(size: 12))
            }

            if includesSavedDetails {
                Toggle(AppLocalization.string("Start in Observe Only Mode"), isOn: $defaultObserveOnly)
                    .font(.system(size: 12))
                Toggle(AppLocalization.string("Favorite"), isOn: $isFavorite)
                    .font(.system(size: 12))
                    .accessibilityIdentifier("add-favorite-toggle")

                if remoteProtocol == .rfb {
                    Toggle(AppLocalization.string("Enable Curtain Mode on Connect"), isOn: $curtainOnConnect)
                        .font(.system(size: 12))
                    if curtainOnConnect {
                        AetherFieldContainer(label: AppLocalization.string("Curtain Message (Optional)"), tokens: tokens) {
                            TextField("", text: $curtainMessage)
                        }
                    }
                }

                AetherFieldContainer(label: AppLocalization.string("MAC Address (Optional)"), tokens: tokens) {
                    TextField("AA:BB:CC:DD:EE:FF", text: $macAddress)
                        .font(.system(size: 12.5, design: .monospaced))
                        .autocorrectionDisabled()
                }
                if !macAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Toggle(AppLocalization.string("Wake Automatically Before Connecting"), isOn: $wakeBeforeConnect)
                        .font(.system(size: 12))
                }

                AetherFieldContainer(label: AppLocalization.string("Notes (Optional)"), tokens: tokens) {
                    TextField("", text: $notes)
                        .accessibilityIdentifier("add-notes-input")
                }
            }

            Divider().overlay(tokens.panelBorderColor)

            Form {
                SSHConnectionFields(
                    draft: $sshDraft,
                    defaultServer: host,
                    savedKeys: viewModel.savedSSHKeys,
                    selectSavedKey: viewModel.selectSavedSSHKey,
                    refreshSavedKeys: { _ = try viewModel.managedSSHKeys() }
                )
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(minHeight: sshDraft.enabled ? 210 : 62)
        }
        .padding(14)
        .background(tokens.panelColor.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
        )
    }

    private func runQuickProbe() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(portString.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else { return }
        isProbing = true
        probeStatusText = AppLocalization.string("Testing…")
        let dev = RemoteDevice(
            name: trimmedHost,
            host: trimmedHost,
            port: port,
            deviceType: deviceType,
            remoteProtocol: remoteProtocol,
            ssh: sshDraft.settings
        )
        Task {
            let result = await HostPortReachabilityProber().probe(device: dev)
            await MainActor.run {
                isProbing = false
                probeSucceeded = result.isReachable
                if result.isReachable {
                    probeStatusText = result.latencyMs.map { AppLocalization.format("Reachable (%d ms)", $0) }
                        ?? AppLocalization.string("Reachable")
                } else {
                    probeStatusText = AppLocalization.string("Unreachable")
                }
            }
        }
    }

    private func submit() {
        guard let request else { return }
        do {
            if let onQuickConnect {
                try onQuickConnect(request, saveComputer)
            } else {
                try viewModel.saveConfiguredDevice(
                    request.device,
                    password: request.password,
                    sshPassword: request.sshPassword,
                    sshPrivateKey: request.sshPrivateKey
                )
            }
            dismiss()
        } catch {
            saveError = AppLocalization.string("Could not save the SSH credentials to Keychain. The computer was not saved.")
                + " " + error.localizedDescription
        }
    }
}

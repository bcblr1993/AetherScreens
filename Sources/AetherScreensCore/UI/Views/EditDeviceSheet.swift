import SwiftUI

/// Streamlined Edit Computer sheet matching the Jump Desktop & dynamic theme specification,
/// keeping 4 core field rows up front and tucking advanced SSH/RDP/WOL settings into a smooth accordion.
public struct EditDeviceSheet: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    public let device: RemoteDevice
    @ObservedObject public var viewModel: DeviceListViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var host: String = ""
    @FocusState private var hostFocused: Bool
    @State private var portString: String = "5900"
    @State private var deviceType: RemoteDevice.DeviceType = .mac
    @State private var remoteProtocol: RemoteDevice.RemoteProtocol = .rfb
    @State private var password: String = ""
    @State private var username: String = ""
    @State private var macAddress: String = ""
    @State private var wakeBeforeConnect: Bool = false
    @State private var isPasswordModified: Bool = false
    @State private var disconnectAction: DisconnectAction = .none
    @State private var isFavorite: Bool = false
    @State private var tagsString: String = ""
    @State private var notes: String = ""
    @State private var curtainOnConnect: Bool = false
    @State private var curtainMessage: String = ""
    @State private var desktopResolution: String = "1920x1080"
    @State private var customWidth: String = "1920"
    @State private var customHeight: String = "1080"
    @State private var remoteAudioEnabled: Bool = true
    @State private var autoFitResolution: Bool = false
    @State private var sharedDirectoryPath: String = ""
    @State private var sharedDirectoryReadOnly: Bool = false
    @State private var defaultObserveOnly: Bool = false
    @State private var scalingOverride: ComputerScalingOverride = .appDefault
    @State private var showAdvancedOptions: Bool = false
    @State private var sshDraft = SSHConnectionDraft()
    @State private var saveError: String?
    @State private var probeStatusText: String?
    @State private var probeSucceeded: Bool = false
    @State private var isProbing: Bool = false

    public init(device: RemoteDevice, viewModel: DeviceListViewModel) {
        self.device = device
        self.viewModel = viewModel
    }

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    private var canSave: Bool {
        sshDraft.isValid
            && !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (UInt16(portString) ?? 0) > 0
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Modal Header with Crisp Emblem / Snapshot
            HStack(spacing: 12) {
                AetherOSEmblemView(deviceType: deviceType, tokens: tokens, size: 24)
                    .frame(width: 38, height: 38)
                    .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(tokens.panelBorderColor, lineWidth: 0.8)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? device.name : name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tokens.inkPrimaryColor)
                        .lineLimit(1)
                    Text(verbatim: "\(host):\(portString)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .monospacedDigit()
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
                    // 1. Sliding Protocol Switcher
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
                        if newProto == .rdp {
                            if portString == "5900" || portString.isEmpty { portString = "3389" }
                            if deviceType == .mac { deviceType = .windows }
                        } else {
                            if portString == "3389" || portString.isEmpty { portString = "5900" }
                            if deviceType == .windows { deviceType = .mac }
                        }
                    }

                    // 2. Host + Port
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

                    // 3. Name + Tags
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
                                            Button(existingTag) { tagsString = existingTag }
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
                                .accessibilityIdentifier("edit-tags-input")
                        }
                    }

                    // 4. Credentials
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
                                .onChange(of: password) { _, _ in
                                    isPasswordModified = true
                                }
                        }
                    }

                    if let saveError {
                        Text(saveError)
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }

                    // 5. Collapsible Advanced Options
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
                .disabled(!canSave || isProbing)

                Spacer()

                Button(AppLocalization.string("Cancel")) {
                    dismiss()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                .keyboardShortcut(.cancelAction)

                Button(AppLocalization.string("Save")) {
                    saveChanges()
                }
                .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
                .disabled(!canSave)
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
        .onAppear(perform: loadDeviceState)
    }

    private var advancedOptionsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                .onChange(of: deviceType) { _, type in
                    if !disconnectAction.isSupported(on: type) { disconnectAction = .none }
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

            Toggle(AppLocalization.string("Start in Observe Only Mode"), isOn: $defaultObserveOnly)
                .font(.system(size: 12))
            Toggle(AppLocalization.string("Favorite"), isOn: $isFavorite)
                .font(.system(size: 12))
                .accessibilityIdentifier("edit-favorite-toggle")

            HStack {
                Text(AppLocalization.string("Default Scaling"))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                Spacer()
                Picker(AppLocalization.string("Default Scaling"), selection: $scalingOverride) {
                    ForEach(ComputerScalingOverride.allCases) { option in
                        Text(AppLocalization.string(option.rawValue)).tag(option)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
            }

            HStack {
                Text(AppLocalization.string("On Disconnect"))
                    .font(.system(size: 12))
                    .foregroundStyle(tokens.inkMutedColor)
                Spacer()
                Picker(AppLocalization.string("Perform Action"), selection: $disconnectAction) {
                    ForEach(DisconnectAction.allCases.filter { $0.isSupported(on: deviceType) }) { action in
                        Text(AppLocalization.string(action.titleKey)).tag(action)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)
                .accessibilityIdentifier("disconnect-action")
            }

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
                    .accessibilityIdentifier("edit-notes-input")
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

    private func loadDeviceState() {
        username = device.username ?? ""
        sshDraft = SSHConnectionDraft(settings: device.ssh)
        do {
            let fingerprint = try viewModel.sshKeyFingerprint(for: device.ssh)
            sshDraft = SSHConnectionDraft(settings: device.ssh, keyFingerprint: fingerprint)
        } catch {
            saveError = (error as? SSHPrivateKey.Failure)?.errorDescription
                ?? AppLocalization.string("Could not read the saved SSH key from Keychain.")
        }
        name = device.name
        host = device.host
        portString = "\(device.port)"
        deviceType = device.deviceType
        remoteProtocol = device.remoteProtocol
        if let dw = device.desktopWidth, let dh = device.desktopHeight {
            let res = "\(dw)x\(dh)"
            if RDPResolutionPickerSection.presets.contains(res) {
                desktopResolution = res
            } else {
                desktopResolution = RDPResolutionPickerSection.customTag
                customWidth = "\(dw)"
                customHeight = "\(dh)"
            }
        } else {
            desktopResolution = "1920x1080"
        }
        remoteAudioEnabled = device.remoteAudioEnabled ?? true
        autoFitResolution = device.autoFitResolution ?? false
        sharedDirectoryPath = device.sharedDirectoryPath ?? ""
        sharedDirectoryReadOnly = device.sharedDirectoryReadOnly ?? false
        defaultObserveOnly = device.defaultObserveOnly ?? false
        scalingOverride = ComputerScalingOverride(mode: device.defaultScalingMode)
        disconnectAction = DisconnectActionStore.shared.load(for: device.id, type: device.deviceType)
        macAddress = device.macAddress ?? ""
        wakeBeforeConnect = device.wakeBeforeConnect ?? false
        isFavorite = device.isFavorite
        tagsString = device.tags.joined(separator: ", ")
        notes = device.notes ?? ""
        curtainOnConnect = device.curtainOnConnect ?? false
        curtainMessage = device.curtainMessage ?? ""
        if device.ssh != nil || !(device.macAddress ?? "").isEmpty {
            showAdvancedOptions = true
        }
        if let savedPwd = DeviceStore.shared.getPassword(for: device) {
            password = savedPwd
        }
        isPasswordModified = false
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

    private func saveChanges() {
        guard let port = UInt16(portString), port > 0 else { return }
        var updatedDev = device
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updatedDev.name = trimmedName.isEmpty ? trimmedHost : trimmedName
        updatedDev.host = trimmedHost
        updatedDev.port = port
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        updatedDev.username = trimmedUser.isEmpty ? nil : trimmedUser
        updatedDev.remoteProtocol = remoteProtocol
        if remoteProtocol == .rdp {
            updatedDev.authMethod = .windowsCredentials
            let dims = RDPResolutionPickerSection.resolvedDimensions(
                selection: desktopResolution,
                customWidth: customWidth,
                customHeight: customHeight
            )
            updatedDev.desktopWidth = dims.width
            updatedDev.desktopHeight = dims.height
            updatedDev.remoteAudioEnabled = remoteAudioEnabled
            updatedDev.autoFitResolution = autoFitResolution
            let trimmedShared = sharedDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
            updatedDev.sharedDirectoryPath = trimmedShared.isEmpty ? nil : trimmedShared
            updatedDev.sharedDirectoryReadOnly = trimmedShared.isEmpty ? nil : sharedDirectoryReadOnly
        } else {
            updatedDev.authMethod = updatedDev.username == nil ? .vncPassword : .macAccount
            updatedDev.desktopWidth = nil
            updatedDev.desktopHeight = nil
            updatedDev.remoteAudioEnabled = nil
            updatedDev.autoFitResolution = nil
            updatedDev.sharedDirectoryPath = nil
            updatedDev.sharedDirectoryReadOnly = nil
        }
        updatedDev.deviceType = deviceType
        let trimmedMac = macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        updatedDev.macAddress = trimmedMac.isEmpty ? nil : trimmedMac
        updatedDev.wakeBeforeConnect = trimmedMac.isEmpty ? nil : wakeBeforeConnect
        updatedDev.ssh = sshDraft.settings
        updatedDev.isFavorite = isFavorite
        updatedDev.tags = tagsString
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        updatedDev.notes = trimmedNotes.isEmpty ? nil : trimmedNotes
        updatedDev.defaultObserveOnly = defaultObserveOnly ? true : nil
        updatedDev.defaultScalingMode = scalingOverride.scalingMode
        if remoteProtocol == .rfb {
            updatedDev.curtainOnConnect = curtainOnConnect ? true : nil
            let trimmedCurtain = curtainMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            updatedDev.curtainMessage = (curtainOnConnect && !trimmedCurtain.isEmpty) ? trimmedCurtain : nil
        } else {
            updatedDev.curtainOnConnect = nil
            updatedDev.curtainMessage = nil
        }

        let newPassword = isPasswordModified
            ? (password.isEmpty ? nil : password)
            : DeviceStore.shared.getPassword(for: device)
        if isPasswordModified && password.isEmpty {
            DeviceStore.shared.clearPassword(for: device)
        }

        do {
            try viewModel.saveConfiguredDevice(
                updatedDev,
                password: newPassword,
                sshPassword: sshDraft.passwordToSave,
                sshPrivateKey: sshDraft.privateKeyToSave
            )
        } catch {
            saveError = AppLocalization.string("Could not save the SSH credentials to Keychain. The computer was not saved.")
                + " " + error.localizedDescription
            return
        }
        DisconnectActionStore.shared.save(disconnectAction, for: device.id)
        viewModel.reload()
        dismiss()
    }
}

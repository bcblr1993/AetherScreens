import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct KeyboardToolbarSettingsView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @Binding var configuration: KeyboardToolbarConfiguration
    @Environment(\.dismiss) private var dismiss

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    public init(configuration: Binding<KeyboardToolbarConfiguration>) { _configuration = configuration }
    private var availablePositions: [KeyboardToolbarConfiguration.Position] {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad { return [.top, .bottom, .floating, .carousel] }
        return [.top, .bottom, .carousel]
        #endif
        return [.top, .bottom]
    }

    private var reorderButtonSize: CGFloat {
        #if canImport(UIKit)
        return 44
        #else
        return 28
        #endif
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            HStack(spacing: 12) {
                Text(AppLocalization.string("Keyboard Toolbar"))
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
            #endif

            Form {
                Section {
                    Picker(AppLocalization.string("Button Size"), selection: $configuration.size) {
                        ForEach(KeyboardToolbarConfiguration.Size.allCases, id: \.self) { size in
                            Text(AppLocalization.string(size.rawValue)).tag(size)
                        }
                    }
                    .accessibilityIdentifier("keyboard-size")
                    Picker(AppLocalization.string("Keyboard Position"), selection: $configuration.position) {
                        ForEach(availablePositions, id: \.self) { position in
                            Text(AppLocalization.string(position.rawValue)).tag(position)
                        }
                    }
                    .accessibilityIdentifier("keyboard-position")
                    Picker(AppLocalization.string("Key Repeat"), selection: $configuration.keyRepeat) {
                        ForEach(KeyboardToolbarConfiguration.KeyRepeat.allCases, id: \.self) { mode in
                            Text(AppLocalization.string(mode.rawValue)).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("keyboard-repeat")
                }
                Section(AppLocalization.string("Buttons and Spacers")) {
                    ForEach($configuration.items) { $item in
                        HStack(spacing: 8) {
                            Toggle(AppLocalization.string(item.action.rawValue), isOn: $item.isVisible)
                                .accessibilityIdentifier("keyboard-visible-\(item.action.rawValue)")
                            Spacer()
                            Button {
                                configuration.move(item.id, by: -1)
                            } label: {
                                Image(systemName: "arrow.up")
                                    .frame(width: reorderButtonSize, height: reorderButtonSize).contentShape(Rectangle())
                            }
                            .accessibilityLabel(AppLocalization.string("Move Up"))
                            .disabled(configuration.items.first?.id == item.id)
                            Button {
                                configuration.move(item.id, by: 1)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .frame(width: reorderButtonSize, height: reorderButtonSize).contentShape(Rectangle())
                            }
                            .accessibilityLabel(AppLocalization.string("Move Down"))
                            .disabled(configuration.items.last?.id == item.id)
                            if item.action == .spacer {
                                Button {
                                    configuration.items.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .frame(width: reorderButtonSize, height: reorderButtonSize).contentShape(Rectangle())
                                }
                                .accessibilityLabel(AppLocalization.string("Remove Spacer"))
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .onMove { configuration.items.move(fromOffsets: $0, toOffset: $1) }
                    Button(AppLocalization.string("Add Spacer")) {
                        configuration.items.append(.init(action: .spacer))
                    }
                }
                #if canImport(UIKit)
                Section {
                    Button(AppLocalization.string("Reset Toolbar")) { configuration = KeyboardToolbarConfiguration() }
                }
                #endif
            }
            .scrollContentBackground(.hidden)
            .background(tokens.stageColor)
            #if os(macOS)
            .formStyle(.grouped)
            #endif

            HStack(spacing: 10) {
                #if os(macOS)
                Button(AppLocalization.string("Reset Toolbar")) {
                    configuration = KeyboardToolbarConfiguration()
                }
                .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))
                #endif
                Spacer()
                Button(AppLocalization.string("Done")) { dismiss() }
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
        .frame(width: 500, height: 560)
        #endif
    }
}

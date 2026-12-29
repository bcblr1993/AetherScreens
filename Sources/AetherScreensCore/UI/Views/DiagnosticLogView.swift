import SwiftUI

/// Real-time diagnostic log inspector styled with the active Aether theme tokens.
public struct DiagnosticLogView: View {
    @Environment(\.aetherTheme) private var themeSnapshot
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var languageSettings = AppLanguageSettings.shared
    @ObservedObject private var logger = AppLogger.shared
    @Environment(\.dismiss) private var dismiss

    @State private var filterText: String = ""
    @State private var selectedLevel: AppLogger.LogLevel? = nil
    @State private var selectedCategory: String? = nil
    @State private var copiedNotice: Bool = false

    public init() {}

    private var tokens: AetherThemeTokens {
        themeSnapshot.tokens(for: colorScheme)
    }

    public var filteredEntries: [AppLogger.LogEntry] {
        logger.entries.filter { entry in
            let matchesLevel = selectedLevel == nil || entry.level == selectedLevel
            let matchesCategory = selectedCategory == nil || entry.category == selectedCategory
            let matchesText = filterText.isEmpty ||
                entry.message.localizedCaseInsensitiveContains(filterText) ||
                entry.category.localizedCaseInsensitiveContains(filterText)
            return matchesLevel && matchesCategory && matchesText
        }
    }

    public var body: some View {
        let entries = filteredEntries
        let categories = logger.availableCategories
        VStack(spacing: 0) {
            // Modal Header
            HStack(spacing: 12) {
                Text(AppLocalization.string("Diagnostic Logs"))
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
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(tokens.panelColor)
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }

            // Filter and Search Bar
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    searchFieldView
                    filterPickersView(categories: categories)
                }
                VStack(alignment: .leading, spacing: 8) {
                    searchFieldView
                    HStack(spacing: 8) {
                        filterPickersView(categories: categories)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(tokens.panelColor)
            .overlay(alignment: .bottom) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }

            // Log Output Terminal Window
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if entries.isEmpty {
                            Text(AppLocalization.string("No log entries match the current filter."))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.60))
                                .padding(20)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            ForEach(entries) { entry in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(entry.formattedTime)
                                        .font(.system(size: 11, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.55))

                                    Text("[\(entry.category)]")
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.42, green: 0.76, blue: 1.0))

                                    Text(entry.message)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(colorForLevel(entry.level))
                                        .textSelection(.enabled)
                                }
                                .id(entry.id)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.055, green: 0.06, blue: 0.075))
                .onChange(of: logger.entries.count) { _, _ in
                    if let lastId = entries.last?.id {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }

            // Unified Bottom Action Toolbar
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    eventCountBadge(count: entries.count)
                    Spacer()
                    actionButtonsRow
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        eventCountBadge(count: entries.count)
                        Spacer()
                    }
                    HStack(spacing: 8) {
                        actionButtonsRow
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(tokens.panelColor)
            .overlay(alignment: .top) {
                Rectangle().fill(tokens.panelBorderColor).frame(height: 0.75)
            }
        }
        .background(tokens.stageColor)
        .environment(\.locale, languageSettings.locale)
        #if os(macOS)
        .frame(width: 660, height: 480)
        #endif
    }

    private var searchFieldView: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(tokens.inkMutedColor)
            TextField(AppLocalization.string("Filter logs..."), text: $filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(tokens.inkPrimaryColor)
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(tokens.inkMutedColor)
                        .frame(minWidth: 24, minHeight: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.string("Clear filter"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(tokens.stageColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tokens.panelBorderColor, lineWidth: 0.85)
        )
    }

    @ViewBuilder
    private func filterPickersView(categories: [String]) -> some View {
        if !categories.isEmpty {
            Picker(AppLocalization.string("Category"), selection: $selectedCategory) {
                Text(AppLocalization.string("All Categories")).tag(String?.none)
                ForEach(categories, id: \.self) { category in
                    Text(category).tag(String?.some(category))
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(minWidth: 104, maxWidth: 126)
        }

        Picker(AppLocalization.string("Level"), selection: $selectedLevel) {
            Text(AppLocalization.string("All Levels")).tag(AppLogger.LogLevel?.none)
            ForEach(AppLogger.LogLevel.allCases, id: \.self) { level in
                Text(AppLocalization.string(level.rawValue)).tag(AppLogger.LogLevel?.some(level))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .frame(minWidth: 96, maxWidth: 112)
    }

    @ViewBuilder
    private func eventCountBadge(count: Int) -> some View {
        Text(AppLocalization.format("%d events", count))
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(tokens.inkMutedColor)
        if copiedNotice {
            Text(AppLocalization.string("Copied to Clipboard!"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 0.19, green: 0.82, blue: 0.35))
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        Button {
            copyLogsToClipboard()
        } label: {
            Label(AppLocalization.string("Copy Logs"), systemImage: "doc.on.doc")
        }
        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))

        Button(role: .destructive) {
            logger.clear()
        } label: {
            Label(AppLocalization.string("Clear"), systemImage: "trash")
        }
        .buttonStyle(AetherSecondaryCapsuleButtonStyle(tokens: tokens))

        Button(AppLocalization.string("Close")) {
            dismiss()
        }
        .buttonStyle(AetherPrimaryCapsuleButtonStyle(tokens: tokens))
        .keyboardShortcut(.cancelAction)
    }

    private func colorForLevel(_ level: AppLogger.LogLevel) -> Color {
        switch level {
        case .debug: return .white.opacity(0.55)
        case .info: return .white.opacity(0.92)
        case .warning: return Color(red: 1.0, green: 0.78, blue: 0.30)
        case .error: return Color(red: 1.0, green: 0.42, blue: 0.42)
        }
    }

    private func copyLogsToClipboard() {
        let text = logger.exportLogs(level: selectedLevel, category: selectedCategory, filterText: filterText)
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif

        withAnimation {
            copiedNotice = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation {
                copiedNotice = false
            }
        }
    }
}

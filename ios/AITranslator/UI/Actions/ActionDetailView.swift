//
//  ActionDetailView.swift
//  TLingo
//
//  Created by Codex on 2025/10/23.
//

import ShareCore
import SwiftUI

struct ActionDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var configurationStore: AppConfigurationStore

    private let actionID: ActionConfig.ID
    private let isNewAction: Bool
    private let starterPrompt: String?
    private let onSave: ((ActionConfig) -> Void)?
    private let isReadOnly: Bool
    @State private var name: String
    @State private var prompt: String
    @State private var outputType: OutputType
    @State private var showsInActionBar: Bool
    @State private var insertion: PromptInsertion?

    @State private var showValidationError = false
    @State private var validationErrorMessage = ""
    @State private var showDeleteConfirmation = false

    @ThemeColors private var colors: AppColorPalette

    init(
        action: ActionConfig?,
        configurationStore: AppConfigurationStore,
        isReadOnly: Bool = false,
        starter: (name: String, prompt: String)? = nil,
        onSave: ((ActionConfig) -> Void)? = nil
    ) {
        _configurationStore = ObservedObject(wrappedValue: configurationStore)
        self.isReadOnly = isReadOnly
        self.onSave = onSave
        starterPrompt = starter?.prompt

        if let action {
            actionID = action.id
            isNewAction = false
            _name = State(initialValue: isReadOnly ? action.displayName : action.name)
            _prompt = State(initialValue: action.prompt)
            _outputType = State(initialValue: action.outputType)
            _showsInActionBar = State(initialValue: configurationStore.isInActionBar(action))
        } else {
            actionID = UUID().uuidString
            isNewAction = true
            let suggestedName = starter?.name ?? ""
            let available = configurationStore.isActionNameAvailable(suggestedName, excluding: nil)
            _name = State(initialValue: available ? suggestedName : "")
            _prompt = State(initialValue: starter?.prompt ?? "")
            _outputType = State(initialValue: .markdown)
            _showsInActionBar = State(initialValue: true)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    nameSection
                    promptSection
                    outputTypeSection

                    if !isReadOnly {
                        Toggle("Show in Action Bar", isOn: $showsInActionBar)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.textPrimary)
                            .tint(colors.accent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(colors.inputBackground)
                            )
                            .accessibilityIdentifier("action_detail_show_in_bar")
                    }

                    if !isNewAction && !isReadOnly {
                        deleteButton
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationBarBackButtonHidden(true)
        .alert("Validation Failed", isPresented: $showValidationError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(validationErrorMessage)
        }
        .alert("Delete Action", isPresented: $showDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                deleteAction()
            }
        } message: {
            Text("Are you sure you want to delete this action? This cannot be undone.")
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isNameTaken: Bool {
        !isReadOnly && !trimmedName.isEmpty
            && !configurationStore.isActionNameAvailable(trimmedName, excluding: isNewAction ? nil : actionID)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !isNameTaken && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var headerBar: some View {
        HStack(spacing: 16) {
            Button {
                dismiss()
            } label: {
                if isNewAction {
                    Text("Cancel")
                        .font(.system(size: 16, weight: .medium))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Back")
                            .font(.system(size: 16, weight: .medium))
                    }
                }
            }
            .foregroundStyle(colors.textPrimary)
            .buttonStyle(.plain)

            Spacer()

            if !isReadOnly {
                Button {
                    saveAction()
                } label: {
                    Text("Save")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(canSave ? colors.accent : colors.textSecondary.opacity(0.5))
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityIdentifier("action_detail_save")
            }
        }
        .overlay {
            if isNewAction {
                Text("New Action")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(colors.background.opacity(0.98))
    }

    private var nameSection: some View {
        section(title: "Name") {
            VStack(alignment: .leading, spacing: 6) {
                TextField(String(), text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(colors.inputBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(colors.error, lineWidth: isNameTaken ? 1 : 0)
                    )
                    .accessibilityIdentifier("action_detail_name")

                if isNameTaken {
                    Text("An action with this name already exists")
                        .font(.system(size: 12))
                        .foregroundStyle(colors.error)
                        .padding(.leading, 4)
                }
            }
        }
        .disabled(isReadOnly)
    }

    private var promptSection: some View {
        section(title: "Prompt") {
            VStack(alignment: .leading, spacing: 10) {
                HighlightingPromptEditor(
                    text: $prompt,
                    textColor: colors.textPrimary,
                    highlightColor: colors.accent,
                    isEditable: !isReadOnly,
                    insertion: insertion
                )
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
                .overlay(alignment: .topLeading) {
                    if prompt.isEmpty && !isReadOnly {
                        PromptTokenText(
                            template: starterPrompt ?? String(
                                localized: "Rewrite {text} as a formal, polite business email in {targetLanguage}. Keep the original meaning, add a greeting and sign-off, and don't add explanations."
                            ),
                            textColor: colors.textSecondary.opacity(0.7),
                            tokenColor: colors.accent.opacity(0.75)
                        )
                        .allowsHitTesting(false)
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(colors.inputBackground)
                )
                .accessibilityIdentifier("action_detail_prompt")

                if !isReadOnly {
                    if starterPrompt != nil {
                        Label("Try replacing “politely” with “casually” or “in one sentence”.", systemImage: "lightbulb")
                            .font(.subheadline)
                            .foregroundStyle(colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    insertTokenRow
                }
            }
        }
        .disabled(isReadOnly)
    }

    private var insertTokenRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PromptToken.insertable, id: \.self) { token in
                    Button {
                        insertion = PromptInsertion(token: token.placeholder)
                    } label: {
                        Text(token == .text ? token.optionalTitle : token.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(colors.accent.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var outputTypeSection: some View {
        section(title: "Output Type") {
            HStack(spacing: 10) {
                ForEach(OutputKind.allCases, id: \.self) { kind in
                    outputTypeCard(kind)
                }
            }
        }
        .disabled(isReadOnly)
    }

    private func outputTypeCard(_ kind: OutputKind) -> some View {
        let isSelected = kind.matches(outputType)
        return Button {
            if !isSelected {
                outputType = kind.outputType
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: kind.outputType.systemImageName)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isSelected ? colors.accent : colors.textSecondary)
                Text(kind.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.textPrimary)
                if let badge = kind.badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(colors.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(colors.accent.opacity(0.12)))
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(colors.cardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(isSelected ? colors.accent : colors.divider, lineWidth: isSelected ? 2 : 1)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var deleteButton: some View {
        Button(role: .destructive) {
            showDeleteConfirmation = true
        } label: {
            Label("Delete Action", systemImage: "trash")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(colors.error)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: TLingoRadius.large, style: .continuous)
                        .fill(colors.error.opacity(0.1))
                )
        }
        .buttonStyle(.plain)
    }

    private func section(
        title: LocalizedStringKey,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(colors.textSecondary)
            content()
        }
    }
}

private extension ActionDetailView {
    enum OutputKind: CaseIterable {
        case freeform
        case translate
        case rewrite

        var outputType: OutputType {
            switch self {
            case .freeform: .markdown
            case .translate: .translate
            case .rewrite: .diff
            }
        }

        var title: String {
            switch self {
            case .freeform: String(localized: "Free-form")
            case .translate: String(localized: "Translate")
            case .rewrite: String(localized: "Rewrite")
            }
        }

        var badge: String? {
            switch self {
            case .freeform: nil
            case .translate: String(localized: "System Translation")
            case .rewrite: String(localized: "Local Diff")
            }
        }

        func matches(_ type: OutputType) -> Bool {
            switch type {
            case .markdown: self == .freeform
            case .translate, .sentencePairs: self == .translate
            case .diff, .grammarCheck: self == .rewrite
            }
        }
    }

    func saveAction() {
        guard canSave else { return }
        let action = ActionConfig(
            id: ActionConfig.customActionID(forName: trimmedName),
            name: trimmedName,
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            outputType: outputType
        )
        handle(
            configurationStore.saveCustomAction(
                action,
                replacing: isNewAction ? nil : actionID,
                showsInActionBar: showsInActionBar
            ),
            savedAction: action
        )
    }

    func deleteAction() {
        guard !isReadOnly else { return }
        handle(configurationStore.deleteCustomAction(id: actionID))
    }

    func handle(_ result: Result<ConfigurationValidationResult?, ConfigurationError>, savedAction: ActionConfig? = nil) {
        switch result {
        case let .success(result) where result?.hasErrors == true:
            validationErrorMessage = result?.errors.map(\.message).joined(separator: "\n") ?? ""
            showValidationError = true
        case .success:
            if let savedAction {
                onSave?(savedAction)
            }
            dismiss()
        case let .failure(error):
            validationErrorMessage = error.localizedDescription
            showValidationError = true
        }
    }
}

enum PromptToken: CaseIterable {
    case targetLanguage
    case sourceLanguage
    case appLanguage
    case text

    static let insertable: [PromptToken] = [.targetLanguage, .sourceLanguage, .appLanguage, .text]

    var placeholder: String {
        switch self {
        case .targetLanguage: "{targetLanguage}"
        case .sourceLanguage: "{sourceLanguage}"
        case .appLanguage: "{appLanguage}"
        case .text: "{text}"
        }
    }

    var title: String {
        switch self {
        case .targetLanguage: String(localized: "Target Language")
        case .sourceLanguage: String(localized: "Source Language")
        case .appLanguage: String(localized: "App Language")
        case .text: String(localized: "Input Text")
        }
    }

    var optionalTitle: String {
        String(localized: "\(title) (Optional)", comment: "Insert button for an optional prompt placeholder")
    }
}

/// Renders a template whose `{token}` placeholders appear as tinted pills, matching the editor's highlight.
private struct PromptTokenText: View {
    let template: String
    let textColor: Color
    let tokenColor: Color

    var body: some View {
        Text(attributed)
            .font(.system(size: 15))
    }

    private var attributed: AttributedString {
        var result = AttributedString()
        var remaining = Substring(template)
        while let open = remaining.firstIndex(of: "{"),
              let close = remaining[open...].firstIndex(of: "}")
        {
            var plain = AttributedString(remaining[..<open])
            plain.foregroundColor = textColor
            result += plain
            let key = remaining[remaining.index(after: open) ..< close]
            if let token = PromptToken.allCases.first(where: { $0.placeholder == "{\(key)}" }) {
                var pill = AttributedString("\u{202F}\(token.title)\u{202F}")
                pill.foregroundColor = tokenColor
                pill.backgroundColor = tokenColor.opacity(0.14)
                pill.font = .system(size: 15, weight: .semibold)
                result += pill
            } else {
                var raw = AttributedString(remaining[open ... close])
                raw.foregroundColor = textColor
                result += raw
            }
            remaining = remaining[remaining.index(after: close)...]
        }
        var tail = AttributedString(remaining)
        tail.foregroundColor = textColor
        result += tail
        return result
    }
}

//
//  ActionsView.swift
//  TLingo
//
//  Created by Codex on 2025/10/23.
//

import ShareCore
import SwiftUI
import UniformTypeIdentifiers

struct ActionsView: View {
    @ObservedObject private var configurationStore: AppConfigurationStore
    @ObservedObject private var preferences = AppPreferences.shared
    private let embedsInNavigationStack: Bool
    private let onDone: (() -> Void)?

    init(
        configurationStore: AppConfigurationStore = .shared,
        embedsInNavigationStack: Bool = true,
        onDone: (() -> Void)? = nil
    ) {
        self.configurationStore = configurationStore
        self.embedsInNavigationStack = embedsInNavigationStack
        self.onDone = onDone
    }

    @State private var navigationPath = NavigationPath()
    @State private var isEditing = false
    @State private var isAddingNewAction = false

    // Validation error state
    @State private var showValidationError = false
    @State private var validationErrorMessage = ""

    // Configuration import/export state
    @State private var isImportPresented = false
    @State private var isExportPresented = false
    @State private var configurationDocument: ConfigurationDocument?
    @State private var importError: String?
    @State private var showExportSuccess = false
    @State private var configEditorItem: ConfigEditorItem?

    @ThemeColors private var colors: AppColorPalette

    var body: some View {
        navigationContainer
            .tint(colors.accent)
            .alert("Validation Failed", isPresented: $showValidationError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(validationErrorMessage)
            }
            .fileImporter(
                isPresented: $isImportPresented,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
            .fileExporter(
                isPresented: $isExportPresented,
                document: configurationDocument,
                contentType: .json,
                defaultFilename: exportFilename
            ) { result in
                handleExport(result)
            }
            .alert(
                "Import Failed",
                isPresented: Binding(
                    get: { importError != nil },
                    set: {
                        if !$0 {
                            importError = nil
                        }
                    }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? "Unknown error")
            }
            .alert("Export Successful", isPresented: $showExportSuccess) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Configuration exported successfully.")
            }
            .sheet(item: $configEditorItem) { item in
                ConfigurationEditorView(
                    name: item.name,
                    initialText: item.text,
                    colors: colors,
                    onSave: { text in
                        saveEditedConfiguration(text)
                        configEditorItem = nil
                    },
                    onDismiss: {
                        configEditorItem = nil
                    }
                )
            }
    }

    @ViewBuilder
    private var navigationContainer: some View {
        if embedsInNavigationStack {
            NavigationStack(path: $navigationPath) {
                content
            }
        } else {
            content
        }
    }

    private var content: some View {
        List {
            Section {
                ForEach(configurationStore.barActions) { action in
                    row(for: action, isInBar: true)
                }
                .onMove(perform: barMoveHandler)
            } header: {
                Text("Action Bar")
            } footer: {
                if isEditing {
                    Text("The first action is the default")
                }
            }

            if !configurationStore.moreActions.isEmpty {
                Section("More") {
                    ForEach(configurationStore.moreActions) { action in
                        row(for: action, isInBar: false)
                    }
                }
            }
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        .environment(\.editMode, Binding<EditMode>.constant(isEditing ? .active : .inactive))
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Actions")
        .toolbar { toolbarContent }
        .navigationDestination(for: ActionConfig.self) { action in
            ActionDetailView(
                action: action,
                configurationStore: configurationStore,
                isReadOnly: configurationStore.isBuiltInAction(action)
            )
        }
        .navigationDestination(isPresented: $isAddingNewAction) {
            ActionDetailView(
                action: nil,
                configurationStore: configurationStore
            )
        }
    }

    private var barMoveHandler: ((IndexSet, Int) -> Void)? {
        isEditing ? { moveBarActions(from: $0, to: $1) } : nil
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
            ToolbarItem(placement: .topBarLeading) {
                editButton
            }
        #else
            if let onDone {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDone)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                editButton
            }
        #endif
        ToolbarItem(placement: .primaryAction) {
            Button {
                isAddingNewAction = true
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add")
            .accessibilityIdentifier("actions_add_button")
        }
        ToolbarItem(placement: .primaryAction) {
            configMenu
        }
    }

    private var editButton: some View {
        Button(isEditing ? String(localized: "Done") : String(localized: "Edit")) {
            withAnimation {
                isEditing.toggle()
            }
        }
        .fontWeight(isEditing ? .semibold : .regular)
        .accessibilityIdentifier("actions_edit_button")
    }

    @ViewBuilder
    private func row(for action: ActionConfig, isInBar: Bool) -> some View {
        let rowContent = ActionRowView(
            action: action,
            isBuiltIn: configurationStore.isBuiltInAction(action),
            modelCount: preferences.enabledModelIDs.count,
            colors: colors
        )
        Group {
            if isEditing {
                HStack(spacing: 12) {
                    Button {
                        setInActionBar(action, !isInBar)
                    } label: {
                        Image(systemName: isInBar ? "minus.circle.fill" : "plus.circle.fill")
                            .font(.system(size: 20))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isInBar ? Color.red : Color.green)
                    }
                    .buttonStyle(.plain)
                    .disabled(isInBar && configurationStore.barActions.count == 1)
                    .accessibilityLabel(isInBar ? "Remove from Action Bar" : "Add to Action Bar")

                    rowContent
                }
            } else {
                NavigationLink(value: action) {
                    rowContent
                }
            }
        }
        .listRowBackground(colors.cardBackground)
    }

    private var configMenu: some View {
        Menu {
            Button {
                openConfigEditor()
            } label: {
                Label("Edit Configuration", systemImage: "doc.text")
            }

            Divider()

            Button {
                isImportPresented = true
            } label: {
                Label("Import Configuration", systemImage: "square.and.arrow.down")
            }

            Button {
                prepareAndExport()
            } label: {
                Label("Export Configuration", systemImage: "square.and.arrow.up")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    // MARK: - Configuration Import/Export

    private var exportFilename: String {
        let baseName = configurationStore.currentConfigurationName ?? "Configuration"
        let sanitized = ConfigurationFileManager.sanitizeFilename(baseName)
        let result = sanitized.isEmpty ? "Configuration" : sanitized
        if result.lowercased().hasSuffix(".json") {
            return result
        }
        return "\(result).json"
    }

    private func prepareAndExport() {
        configurationDocument = ConfigurationDocument(configuration: configurationStore.configuration)
        isExportPresented = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }

            guard url.startAccessingSecurityScopedResource() else {
                importError = "Unable to access the selected file."
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                let data = try Data(contentsOf: url)
                let config = try AppConfiguration(importing: data)
                let baseName = url.deletingPathExtension().lastPathComponent
                try configurationStore.adopt(config, named: uniqueConfigurationName(from: baseName))
            } catch {
                importError = error.localizedDescription
            }

        case let .failure(error):
            importError = error.localizedDescription
        }
    }

    private func handleExport(_ result: Result<URL, Error>) {
        switch result {
        case .success:
            showExportSuccess = true
        case let .failure(error):
            importError = error.localizedDescription
        }
    }

    private func uniqueConfigurationName(from baseName: String) -> String {
        var candidate = baseName
        var counter = 2
        while ConfigurationFileManager.shared.configurationExists(named: candidate) {
            candidate = "\(baseName) \(counter)"
            counter += 1
        }
        return candidate
    }

    private func openConfigEditor() {
        do {
            configEditorItem = try ConfigEditorItem(
                name: configurationStore.currentConfigurationName ?? "Configuration",
                text: String(decoding: configurationStore.configuration.jsonData(), as: UTF8.self)
            )
        } catch {
            importError = error.localizedDescription
        }
    }

    private func saveEditedConfiguration(_ jsonString: String) {
        do {
            let config = try AppConfiguration(importing: Data(jsonString.utf8))
            try configurationStore.adopt(config, named: configurationStore.currentConfigurationName ?? "Default")
        } catch {
            importError = error.localizedDescription
        }
    }

    private func setInActionBar(_ action: ActionConfig, _ isShown: Bool) {
        var barActions = configurationStore.barActions
        if isShown {
            barActions.append(action)
        } else {
            barActions.removeAll { $0.id == action.id }
        }
        withAnimation {
            report(configurationStore.updateActionBar(barActions))
        }
    }

    private func moveBarActions(from source: IndexSet, to destination: Int) {
        var barActions = configurationStore.barActions
        barActions.move(fromOffsets: source, toOffset: destination)
        report(configurationStore.updateActionBar(barActions))
    }

    private func report(_ result: Result<ConfigurationValidationResult?, ConfigurationError>) {
        switch result {
        case let .success(result) where result?.hasErrors == true:
            validationErrorMessage = result?.errors.map(\.message).joined(separator: "\n") ?? ""
            showValidationError = true
        case .success:
            break
        case let .failure(error):
            validationErrorMessage = error.localizedDescription
            showValidationError = true
        }
    }
}

extension View {
    /// Half sheet on iPhone, a sized window sheet on Mac.
    func actionsSheetPresentation() -> some View {
        #if os(iOS)
            presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        #else
            frame(minWidth: 480, idealWidth: 520, minHeight: 560, idealHeight: 640)
        #endif
    }
}

private extension ActionsView {
    struct ActionRowView: View {
        let action: ActionConfig
        let isBuiltIn: Bool
        let modelCount: Int
        let colors: AppColorPalette

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: action.symbolName)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.accent)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(colors.accent.opacity(0.12))
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(action.displayName)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(colors.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(isBuiltIn ? String(localized: "Built-in") : String(localized: "Custom"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isBuiltIn ? colors.textSecondary : colors.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(
                                Capsule().fill(isBuiltIn ? colors.textSecondary.opacity(0.12) : colors.accent.opacity(0.12))
                            )
                        if modelCount > 0 {
                            Text(
                                String(
                                    format: NSLocalizedString("%lld models", comment: "Number of models"),
                                    Int64(modelCount)
                                )
                            )
                            .font(.system(size: 13))
                            .foregroundStyle(colors.textSecondary)
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}

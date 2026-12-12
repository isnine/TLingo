//
//  OnboardingTrialSheet.swift
//  TLingo
//
//  Bottom sheet for the onboarding "try premium" step. Reuses
//  `CompactTranslationView` so the experience visually matches the system
//  Translation extension — same header, same action chip, same streaming
//  result card. The only twist is a HomeViewModel locked to selected
//  premium models in onboarding-trial mode, which routes the request
//  through `LLMService.perform(... onboardingTrial: true ...)` so the
//  Worker bypasses the premium entitlement check.
//

#if os(iOS)
    import os
    import ShareCore
    import SwiftUI

    private let logger = os.Logger(subsystem: "com.zanderwang.AITranslator", category: "OnboardingTrial")

    struct OnboardingTrialSheet: View {
        enum Mode {
            case translation
            case grammarCheck

            var title: LocalizedStringKey {
                switch self {
                case .translation: "Translate"
                case .grammarCheck: "Grammar Check"
                }
            }

            var outputType: OutputType {
                switch self {
                case .translation: .translate
                case .grammarCheck: .grammarCheck
                }
            }
        }

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.dismiss) private var dismiss

        let mode: Mode
        let inputText: String
        let trialModels: [ModelConfig]

        private let onSuccess: ([ModelConfig]) -> Void
        @StateObject private var viewModel: HomeViewModel
        @State private var hasStarted = false

        @ThemeColors private var colors: AppColorPalette

        init(
            mode: Mode = .grammarCheck,
            inputText: String,
            trialModels: [ModelConfig],
            onSuccess: @escaping ([ModelConfig]) -> Void
        ) {
            self.onSuccess = onSuccess
            self.mode = mode
            self.inputText = inputText
            self.trialModels = trialModels
            _viewModel = StateObject(wrappedValue: HomeViewModel(
                supportsAppleTranslate: false,
                onboardingTrialModels: trialModels
            ))
        }

        private var successfulModels: [ModelConfig] {
            viewModel.modelRuns.compactMap { run in
                guard case let .success(result) = run.status,
                      !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !result.sentencePairs.isEmpty
                else { return nil }
                return run.model
            }
        }

        var body: some View {
            NavigationStack {
                CompactTranslationView(
                    viewModel: viewModel,
                    onReplace: nil,
                    onConversation: nil
                )
                .onChange(of: successfulModels.map(\.id)) { _, ids in
                    if !ids.isEmpty {
                        onSuccess(successfulModels)
                    }
                }
                .navigationTitle(mode.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.textSecondary)
                        }
                        .accessibilityLabel("Close")
                    }
                }
            }
            .onAppear { startTrialIfNeeded() }
            .sheet(item: $viewModel.selectedDebugNetworkRecord) { record in
                NavigationStack {
                    NetworkRequestDetailView(record: record)
                }
            }
        }

        private func startTrialIfNeeded() {
            guard !hasStarted else { return }
            hasStarted = true
            let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                logger.debug("Trial sheet opened with empty input; skipping auto-trigger")
                return
            }
            viewModel.refreshConfiguration()
            guard let action = viewModel.actions.first(where: { $0.outputType == mode.outputType }) else {
                logger.error("Trial sheet found no matching action for \(String(describing: mode)); skipping auto-trigger")
                return
            }
            viewModel.selectAction(action)
            viewModel.inputText = trimmed
            viewModel.performSelectedAction()
        }
    }
#endif

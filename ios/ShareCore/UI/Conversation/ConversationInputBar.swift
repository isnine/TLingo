import SwiftUI

/// Bottom input bar shared by all conversation surfaces.
public struct ConversationInputBar: View {
    @Binding var text: String
    @Binding var selectedModel: ModelConfig
    let isStreaming: Bool
    let canSend: Bool
    let availableModels: [ModelConfig]
    let images: [ImageAttachment]
    let onRemoveImage: ((UUID) -> Void)?
    let onAddImages: (([PlatformImage]) -> Void)?
    let onRequiresPro: (() -> Void)?
    let placeholder: String
    let focusOnAppear: Bool
    let onSend: () -> Void
    let onStop: () -> Void

    @State private var editorHeight: CGFloat = 36
    @State private var showModelSelectionSheet = false

    @ThemeColors private var colors: AppColorPalette

    public init(
        text: Binding<String>,
        selectedModel: Binding<ModelConfig>,
        isStreaming: Bool,
        canSend: Bool,
        availableModels: [ModelConfig] = [],
        images: [ImageAttachment] = [],
        onRemoveImage: ((UUID) -> Void)? = nil,
        onAddImages: (([PlatformImage]) -> Void)? = nil,
        onRequiresPro: (() -> Void)? = nil,
        placeholder: String = String(localized: "Ask for follow-up changes"),
        focusOnAppear: Bool = false,
        onSend: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        _text = text
        _selectedModel = selectedModel
        self.isStreaming = isStreaming
        self.canSend = canSend
        self.availableModels = availableModels
        self.images = images
        self.onRemoveImage = onRemoveImage
        self.onAddImages = onAddImages
        self.onRequiresPro = onRequiresPro
        self.placeholder = placeholder
        self.focusOnAppear = focusOnAppear
        self.onSend = onSend
        self.onStop = onStop
    }

    public var body: some View {
        inputSurface
        #if os(macOS)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        #else
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 12)
        #endif
    }

    @ViewBuilder
    private var inputSurface: some View {
        #if os(macOS)
            inputSurfaceContent
        #else
            GlassEffectContainer(spacing: 8) {
                inputSurfaceContent
            }
        #endif
    }

    private var inputSurfaceContent: some View {
        VStack(spacing: 8) {
            if !images.isEmpty {
                ImageAttachmentPreview(images: images, onRemove: { onRemoveImage?($0) })
                    .padding(.horizontal, 44)
            }

            HStack(alignment: .bottom, spacing: 8) {
                if !availableModels.isEmpty {
                    modelSelectionButton
                }

                composerSurface
            }
        }
    }

    private var composerSurface: some View {
        HStack(alignment: .bottom, spacing: 4) {
            textEditor

            actionButton
                .padding(4)
        }
        .tlingoGlassCapsule(.chrome)
    }

    @ViewBuilder
    private var textEditor: some View {
        #if os(macOS)
            AutoPasteTextEditor(
                text: $text,
                placeholder: placeholder,
                onImagePaste: onAddImages,
                onContentHeightChange: updateEditorHeight,
                onSubmit: {
                    if canSend {
                        onSend()
                    }
                },
                fontSize: 13,
                textContainerInset: NSSize(width: 4, height: 2),
                showsVerticalScroller: false,
                hidePlaceholderWhenFocused: true,
                autoFocus: focusOnAppear
            )
            .frame(height: editorHeight, alignment: .topLeading)
            .padding(.leading, 12)
        #else
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 14))
                        .foregroundStyle(colors.textSecondary)
                        .padding(.top, 8)
                        .padding(.leading, 4)
                }

                AutoPasteTextEditor(
                    text: $text,
                    placeholder: placeholder,
                    onPaste: { _ in },
                    onImagePaste: onAddImages,
                    onContentHeightChange: updateEditorHeight,
                    onSubmit: {
                        if canSend {
                            onSend()
                        }
                    },
                    autoFocus: focusOnAppear
                )
            }
            .frame(height: editorHeight, alignment: .topLeading)
            .padding(.leading, 12)
        #endif
    }

    private func updateEditorHeight(_ height: CGFloat) {
        editorHeight = min(max(height, 36), 92)
    }

    private var modelSelectionButton: some View {
        Button {
            showModelSelectionSheet = true
        } label: {
            Image(systemName: "cpu")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(colors.textPrimary)
                .frame(width: 40, height: 40)
                .tlingoGlassCircle(.control, interactive: true)
        }
        .buttonStyle(.plain)
        .help(selectedModel.displayName)
        .accessibilityLabel("Models")
        .accessibilityValue(selectedModel.displayName)
        .accessibilityIdentifier("conversation_model_picker")
        .sheet(isPresented: $showModelSelectionSheet) {
            ModelSelectionSheet(
                selectedModel: $selectedModel,
                availableModels: availableModels,
                onRequiresPro: onRequiresPro
            )
        }
    }

    // MARK: - Send / Stop Button

    @ViewBuilder
    private var actionButton: some View {
        if isStreaming {
            Button(action: onStop) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onAccent)
                    .frame(width: 32, height: 32)
                    .tlingoGlassCircle(.destructive, interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
        } else {
            Button(action: onSend) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(canSend ? colors.onAccent : colors.textSecondary.opacity(0.45))
                    .frame(width: 32, height: 32)
                    .tlingoGlassCircle(canSend ? .prominent : .control, interactive: canSend)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
    }
}

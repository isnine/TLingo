//
//  OnboardingTypewriter.swift
//  TLingo
//
//  First page of onboarding: a typewriter that greets the user in their own
//  language, then translates whatever they pick or type with the free models.
//

#if os(iOS)
    import Observation
    import ShareCore
    import SwiftUI

    /// Prints one sheet at a time. Translations may arrive faster than they are typed, so each row keeps both.
    @MainActor
    @Observable
    final class OnboardingTypewriter {
        struct Row: Identifiable {
            let id: String
            var model: String?
            var text = ""
            var typed = 0
            var isComplete = false

            var visibleText: String {
                String(text.prefix(typed))
            }
        }

        struct Sheet {
            var number = 1
            var source = ""
            var typedSource = 0
            var languages: String?
            var rows: [Row] = []
            var isFinished = false
            var error: Error?
            var hasFailed = false
        }

        private(set) var sheet = Sheet()
        /// The row being typed, or nil while the source line is.
        private(set) var currentRow: Int?
        private(set) var pressedKey: Character?
        private(set) var spoolAngle = 0.0
        private(set) var keystrokes = 0
        private(set) var carriageReturns = 0
        private(set) var hasGreeted = false
        private(set) var isDrafting = false

        private var printing: Task<Void, Never>?
        private var keyRelease: Task<Void, Never>?
        private var foreignCode = "es"
        private let reducesMotion = UIAccessibility.isReduceMotionEnabled

        /// How far the carriage has moved along the current line, 0...1.
        var carriageProgress: Double {
            if let currentRow, sheet.rows.indices.contains(currentRow) {
                let row = sheet.rows[currentRow]
                return row.text.isEmpty ? 0 : Double(row.typed) / Double(row.text.count)
            }
            return sheet.source.isEmpty ? 0 : Double(sheet.typedSource) / Double(sheet.source.count)
        }

        // MARK: - Printing

        func greet(in language: TargetLanguageOption) {
            guard !hasGreeted, printing == nil else { return }
            let greeting = OnboardingTypewriterText.greeting(for: language)
            foreignCode = greeting.languageCode
            sheet = Sheet(
                source: greeting.text,
                languages: languagePair(from: greeting.languageCode, to: language),
                rows: greeting.translations.enumerated().map { index, text in
                    Row(id: "greeting-\(index)", text: text, isComplete: true)
                }
            )
            printing = Task {
                try? await Task.sleep(for: .milliseconds(reducesMotion ? 0 : 450))
                await typeSheet()
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.4)) { hasGreeted = true }
            }
        }

        /// Prints `text` on a new sheet, or below the draft that is already on the current one.
        func translate(
            _ text: String,
            target: TargetLanguageOption,
            loadModels: @escaping @MainActor () async -> [ModelConfig]
        ) {
            printing?.cancel()
            hasGreeted = true
            let continuesDraft = isDrafting && sheet.source == text
            isDrafting = false
            let languages = OnboardingLiveTranslator.languages(of: text, preferredTarget: target, foreignCode: foreignCode)
            if let source = languages.sourceCode, languages.target.rawValue != foreignCode {
                foreignCode = source
            }
            if !continuesDraft {
                startSheet(source: text)
            }
            withAnimation(.smooth(duration: 0.3)) {
                sheet.languages = languagePair(from: languages.sourceCode, to: languages.target)
            }

            printing = Task {
                async let typing: Void = typeSource()
                let models = await loadModels()
                await typing
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.3)) {
                    sheet.rows = models.map { Row(id: $0.id, model: $0.displayName) }
                }
                let number = sheet.number
                async let answers: Void = OnboardingLiveTranslator.translate(
                    text,
                    languages: languages,
                    models: models,
                    onPartial: { [weak self] modelID, partial in
                        Task { @MainActor in self?.receive(partial, from: modelID, sheet: number, isComplete: false) }
                    },
                    onResult: { [weak self] result in self?.receive(result, sheet: number) }
                )
                await typeRows()
                await answers
            }
        }

        /// Mirrors the text field on the paper, one key press for each edit.
        func draft(_ text: String) {
            guard !text.isEmpty || isDrafting else { return }
            if !isDrafting {
                printing?.cancel()
                hasGreeted = true
                startSheet(source: "")
                isDrafting = true
            }
            let isTyping = text.count > sheet.source.count
            sheet.source = text
            sheet.typedSource = text.count
            if isTyping, let character = text.last {
                press(character)
            }
        }

        private func startSheet(source: String) {
            currentRow = nil
            withAnimation(reducesMotion ? nil : .smooth(duration: 0.45)) {
                sheet = Sheet(number: sheet.number + 1, source: source)
            }
            carriageReturns += 1
        }

        private func receive(_ text: String, from modelID: String, sheet number: Int, isComplete: Bool) {
            guard sheet.number == number, let index = sheet.rows.firstIndex(where: { $0.id == modelID }),
                  !sheet.rows[index].isComplete
            else { return }
            sheet.rows[index].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            sheet.rows[index].isComplete = isComplete
        }

        private func receive(_ result: ModelExecutionResult, sheet number: Int) {
            switch result.response {
            case let .success(text):
                receive(text, from: result.modelID, sheet: number, isComplete: true)
            case let .failure(error):
                guard sheet.number == number else { return }
                sheet.error = error
                withAnimation(.smooth(duration: 0.3)) {
                    sheet.rows.removeAll { $0.id == result.modelID }
                    sheet.hasFailed = sheet.rows.isEmpty
                }
            }
        }

        // MARK: - Typing

        private func typeSheet() async {
            await typeSource()
            await typeRows()
        }

        private func typeSource() async {
            while !Task.isCancelled, sheet.typedSource < sheet.source.count {
                await type(sheet.source, at: sheet.typedSource) { self.sheet.typedSource += 1 }
            }
        }

        /// A failed model removes its row, so the position is looked up again after every wait.
        private func typeRows() async {
            var typedIDs: Set<String> = []
            while !Task.isCancelled, let id = sheet.rows.first(where: { !typedIDs.contains($0.id) })?.id {
                carriageReturns += 1
                while !Task.isCancelled, let index = sheet.rows.firstIndex(where: { $0.id == id }) {
                    if currentRow != index {
                        withAnimation(.smooth(duration: 0.3)) { currentRow = index }
                    }
                    let row = sheet.rows[index]
                    if row.typed < row.text.count {
                        await type(row.text, at: row.typed) {
                            guard let index = self.sheet.rows.firstIndex(where: { $0.id == id }) else { return }
                            self.sheet.rows[index].typed += 1
                        }
                    } else if row.isComplete {
                        sheet.rows[index].typed = row.text.count
                        break
                    } else {
                        try? await Task.sleep(for: .milliseconds(30))
                    }
                }
                typedIDs.insert(id)
            }
            guard !Task.isCancelled, !sheet.rows.isEmpty else { return }
            withAnimation(.smooth(duration: 0.3)) { sheet.isFinished = true }
        }

        private func type(_ text: String, at position: Int, advance: () -> Void) async {
            if !reducesMotion {
                press(text[text.index(text.startIndex, offsetBy: position)])
                // Long sentences type faster so that no line takes much more than a second.
                let pace = min(52, max(16, 1300 / text.count))
                guard (try? await Task.sleep(for: .milliseconds(pace))) != nil else { return }
            }
            advance()
        }

        private func press(_ character: Character) {
            guard !reducesMotion else { return }
            pressedKey = Self.key(for: character)
            withAnimation(.linear(duration: 0.065)) { spoolAngle += 9 }
            if !character.isWhitespace {
                keystrokes += 1
            }
            keyRelease?.cancel()
            keyRelease = Task {
                guard (try? await Task.sleep(for: .milliseconds(45))) != nil else { return }
                pressedKey = nil
            }
        }

        private static let keys = Array("qwertyuiopasdfghjklzxcvbnm")

        /// Scripts without a key of their own still move the machine: every character always hits the same key.
        private static func key(for character: Character) -> Character? {
            guard !character.isWhitespace else { return nil }
            let folded = String(character).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            if let letter = folded.first, keys.contains(letter) || letter == "," || letter == "?" {
                return letter
            }
            let scalar = character.unicodeScalars.first?.value ?? 0
            return keys[Int(scalar) % keys.count]
        }

        private func languagePair(from sourceCode: String?, to target: TargetLanguageOption) -> String {
            let source = sourceCode.flatMap(TargetLanguageOption.init(rawValue:))?.nativeName ?? "…"
            return "\(source) → \(target.nativeName)"
        }
    }

    struct TypewriterHero: View {
        static let size = CGSize(width: 360, height: 512)
        private static let paperWindowHeight: CGFloat = 290

        let typewriter: OnboardingTypewriter
        let onRetry: () -> Void
        let onOpenSettings: () -> Void

        @State private var isSeated = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var sheet: OnboardingTypewriter.Sheet {
            typewriter.sheet
        }

        var body: some View {
            let ready = isSeated || reduceMotion
            VStack(spacing: -36) {
                paperWindow
                    .offset(x: reduceMotion ? 0 : 8 - 16 * typewriter.carriageProgress)
                    .rotation3DEffect(.degrees(reduceMotion ? 0 : -3), axis: (1, 0, 0), anchor: .bottom)
                machine
                    .offset(y: ready ? 0 : -22)
                    .rotation3DEffect(.degrees(ready ? 0 : 10), axis: (1, 0, 0), anchor: .bottom)
            }
            .frame(width: Self.size.width, height: Self.size.height, alignment: .bottom)
            .background(alignment: .bottom) {
                Ellipse()
                    .fill(Color(rgb: 0x512708).opacity(ready ? 0.36 : 0.14))
                    .frame(width: 308, height: 37)
                    .blur(radius: 14)
                    .offset(y: -3)
            }
            .environment(\.colorScheme, .light)
            .onAppear {
                withAnimation(.spring(duration: 0.52, bounce: 0.22)) { isSeated = true }
            }
            .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: isSeated) { _, _ in !reduceMotion }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.42), trigger: typewriter.carriageReturns) { _, _ in
                !reduceMotion
            }
            .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.35), trigger: typewriter.keystrokes) { _, count in
                // Every third key: haptics cannot keep up with the typing.
                count.isMultiple(of: 3) && !reduceMotion
            }
            .sensoryFeedback(.success, trigger: sheet.isFinished) { _, isFinished in
                isFinished && typewriter.hasGreeted
            }
        }

        private var paperWindow: some View {
            ZStack(alignment: .bottom) {
                paper
                    .id(sheet.number)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(y: 120),
                        removal: .offset(y: -Self.paperWindowHeight).combined(with: .opacity)
                    ))
            }
            .padding(.horizontal, 26)
            .frame(height: Self.paperWindowHeight, alignment: .bottom)
            .clipped()
        }

        private var paper: some View {
            ReceiptPaper(
                width: 268,
                spacing: 9,
                insets: EdgeInsets(top: 12, leading: 20, bottom: 44, trailing: 20),
                scallopBottom: false
            ) {
                line(sheet.source, typed: sheet.typedSource, isCurrent: typewriter.currentRow == nil && !sheet.isFinished)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                if let languages = sheet.languages {
                    ReceiptRule()
                    HStack {
                        Text(verbatim: languages)
                        Spacer(minLength: 8)
                        Text(verbatim: String(format: "No. %03d", sheet.number))
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                    .lineLimit(1)
                }
                ForEach(Array(sheet.rows.enumerated()), id: \.element.id) { index, row in
                    if index <= typewriter.currentRow ?? -1 {
                        VStack(alignment: .leading, spacing: 2) {
                            if let model = row.model {
                                Text(verbatim: model)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                            }
                            line(row.text, typed: row.typed, isCurrent: index == typewriter.currentRow && !sheet.isFinished)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if sheet.hasFailed {
                    OnboardingInlineRecoveryView(
                        message: OnboardingNetworkError.userFacingMessage(
                            for: sheet.error, fallback: String(localized: "No response")
                        ),
                        alignment: .leading,
                        showsOpenSettings: OnboardingNetworkError.isConnectivityError(sheet.error),
                        onRetry: onRetry,
                        onOpenSettings: onOpenSettings
                    )
                } else if sheet.isFinished {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(OnboardingPaperPalette.success)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                }
            }
        }

        /// The untyped rest of a line is laid out invisibly, so words never jump to the next line while they are typed.
        /// The cursor underlines the next character because a cursor of its own width could wrap.
        private func line(_ text: String, typed: Int, isCurrent: Bool) -> some View {
            let visible = Text(verbatim: String(text.prefix(typed)))
            let next = Text(verbatim: String(text.dropFirst(typed).prefix(1)))
                .foregroundStyle(.clear)
                .underline(isCurrent, color: OnboardingPaperPalette.accent)
            let rest = Text(verbatim: String(text.dropFirst(typed + 1))).foregroundStyle(.clear)
            return Text("\(visible)\(next)\(rest)")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: text))
        }

        // MARK: - Machine

        private var machine: some View {
            Image("OnboardingTypewriter")
                .resizable()
                .frame(width: 360, height: 258)
                .shadow(color: .black.opacity(0.16), radius: 4, y: 5)
                .overlay {
                    ForEach([-96, 96], id: \.self) { offset in
                        spool
                            .position(x: 180 + CGFloat(offset), y: 57.5)
                    }
                    keyRow("qwertyuiop", y: 129)
                    keyRow("asdfghjkl", y: 148)
                    keyRow("zxcvbnm,?", y: 167)
                }
                .environment(\.layoutDirection, .leftToRight)
                .accessibilityHidden(true)
        }

        private var spool: some View {
            ZStack {
                ForEach(0 ..< 6, id: \.self) { index in
                    Circle()
                        .fill(Color.black.opacity(0.66))
                        .frame(width: 7, height: 7)
                        .shadow(color: .white.opacity(0.36), radius: 0.5, y: 1)
                        .offset(y: -15)
                        .rotationEffect(.degrees(Double(index) * 60))
                }
            }
            .rotationEffect(.degrees(typewriter.spoolAngle))
            .scaleEffect(x: 1, y: 0.62)
        }

        private func keyRow(_ letters: String, y centerY: CGFloat) -> some View {
            HStack(spacing: 0) {
                ForEach(Array(letters), id: \.self) { letter in
                    let pressed = typewriter.pressedKey == letter
                    Image("OnboardingKey")
                        .resizable()
                        .frame(width: 28, height: 28)
                        .overlay {
                            Text(verbatim: String(letter).uppercased())
                                .font(.system(size: 10, weight: .heavy, design: .rounded))
                                .foregroundStyle(OnboardingPaperPalette.ink)
                                .scaleEffect(x: 1, y: 0.85)
                                .offset(y: -2)
                        }
                        .shadow(color: .black.opacity(0.6), radius: pressed ? 0.5 : 2, y: pressed ? 1 : 4)
                        .offset(y: pressed ? 4 : 0)
                        .animation(.easeOut(duration: pressed ? 0.025 : 0.07), value: pressed)
                }
            }
            .position(x: 180, y: centerY)
        }
    }

    /// The typewriter with the sentences to pick and the field to type in. `footer` stays below them until the keyboard is up.
    struct TypewriterPage<Footer: View>: View {
        let target: TargetLanguageOption
        let loadModels: @MainActor () async -> [ModelConfig]
        let onOpenSettings: () -> Void
        @ViewBuilder let footer: () -> Footer

        @State private var typewriter = OnboardingTypewriter()
        @State private var input = ""
        @State private var lastText = ""
        @FocusState private var isTyping: Bool
        @Environment(\.colorScheme) private var colorScheme

        private var paper: OnboardingPaperPalette {
            OnboardingPaperPalette(colorScheme: colorScheme)
        }

        private var trimmedInput: String {
            input.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var body: some View {
            VStack(spacing: isTyping ? 10 : 20) {
                GeometryReader { proxy in
                    let size = TypewriterHero.size
                    let scale = min(1, proxy.size.width / size.width, proxy.size.height / size.height)
                    TypewriterHero(typewriter: typewriter, onRetry: { translate(lastText) }, onOpenSettings: onOpenSettings)
                        .contentShape(Rectangle())
                        .onTapGesture { isTyping = true }
                        .scaleEffect(max(scale, 0.1))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }

                ZStack {
                    if typewriter.hasGreeted {
                        VStack(spacing: 12) {
                            if !isTyping {
                                samples
                            }
                            inputField
                        }
                        .transition(.opacity.combined(with: .offset(y: 12)))
                    } else {
                        Text("One sentence, many translations")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(paper.title)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.7)
                            .transition(.opacity)
                    }
                }
                .frame(height: isTyping ? 50 : 106)

                if !isTyping {
                    footer()
                }
            }
            .padding(.bottom, isTyping ? 10 : 0)
            .animation(.smooth(duration: 0.3), value: isTyping)
            .onAppear { typewriter.greet(in: target) }
            .onChange(of: input) { _, text in
                typewriter.draft(text)
            }
        }

        private var samples: some View {
            HStack(spacing: 8) {
                ForEach(OnboardingTypewriterText.samples(for: target)) { sample in
                    Button {
                        translate(sample.text)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: sample.systemImage)
                                .foregroundStyle(OnboardingPaperPalette.accent)
                                .accessibilityHidden(true)
                            Text(verbatim: sample.text)
                                .foregroundStyle(paper.title)
                                .lineLimit(1)
                        }
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(fieldFill))
                        .overlay(Capsule().stroke(OnboardingPaperPalette.rule.opacity(0.5), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("onboarding_sample_\(sample.languageCode)")
                }
            }
        }

        private var inputField: some View {
            HStack(spacing: 8) {
                TextField("Type or paste text", text: $input)
                    .font(.system(size: 16))
                    .foregroundStyle(paper.title)
                    .focused($isTyping)
                    .submitLabel(.send)
                    .onSubmit(submit)
                    .accessibilityIdentifier("onboarding_typewriter_input")
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(paper.buttonText)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(trimmedInput.isEmpty ? paper.disabledButtonFill : paper.buttonFill))
                        .contentShape(Rectangle().inset(by: -5))
                }
                .buttonStyle(.plain)
                .disabled(trimmedInput.isEmpty)
                .accessibilityLabel("Translate")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 50)
            .background(Capsule().fill(fieldFill))
            .overlay(Capsule().stroke(OnboardingPaperPalette.rule.opacity(0.5), lineWidth: 1))
            .contentShape(Capsule())
            .onTapGesture { isTyping = true }
        }

        private var fieldFill: Color {
            colorScheme == .dark ? .white.opacity(0.08) : paper.paper
        }

        private func submit() {
            let text = trimmedInput
            guard !text.isEmpty else { return }
            translate(text)
            input = ""
            isTyping = false
        }

        private func translate(_ text: String) {
            lastText = text
            typewriter.translate(text, target: target, loadModels: loadModels)
        }
    }
#endif

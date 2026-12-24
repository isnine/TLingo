//
//  OnboardingReceiptViews.swift
//  TLingo
//

#if os(iOS)
    import ShareCore
    import SwiftUI

    struct OnboardingPaperPalette {
        let colorScheme: ColorScheme

        static let ink = Color(rgb: 0x2A2622)
        static let inkSecondary = Color(rgb: 0x6B6258)
        static let rule = Color(rgb: 0xB5AA9C)
        static let accent = Color(rgb: 0xD9622B)
        static let accentDeep = Color(rgb: 0xC95A1D)
        static let success = Color(rgb: 0x3F7A2E)

        private var isDark: Bool {
            colorScheme == .dark
        }

        var background: LinearGradient {
            LinearGradient(
                colors: isDark
                    ? [Color(rgb: 0x1A1612), Color(rgb: 0x121010)]
                    : [Color(rgb: 0xF7F3EC), Color(rgb: 0xEFE9DF)],
                startPoint: .top,
                endPoint: .bottom
            )
        }

        var solidBackground: Color {
            isDark ? Color(rgb: 0x121010) : Color(rgb: 0xEFE9DF)
        }

        var paper: Color {
            isDark ? Color(rgb: 0xEBE4D6) : Color(rgb: 0xFBF8F1)
        }

        var title: Color {
            isDark ? .white : Color(rgb: 0x1C1C22)
        }

        var subtitle: Color {
            isDark ? .white.opacity(0.65) : .black.opacity(0.6)
        }

        var buttonFill: Color {
            isDark ? Color(rgb: 0xF3ECE3) : Self.ink
        }

        var buttonText: Color {
            isDark ? Color(rgb: 0x1C1C22) : .white
        }

        var disabledButtonFill: Color {
            isDark ? .white.opacity(0.28) : Self.ink.opacity(0.28)
        }

        var secondaryText: Color {
            isDark ? .white.opacity(0.85) : Self.ink
        }

        var dotActive: Color {
            isDark ? Color(rgb: 0xF3ECE3) : Self.ink
        }

        var dotInactive: Color {
            isDark ? .white.opacity(0.25) : .black.opacity(0.25)
        }

        var shadow: Color {
            isDark ? .black.opacity(0.5) : Color(rgb: 0x503214).opacity(0.14)
        }
    }

    extension Color {
        init(rgb: UInt32) {
            self.init(
                .sRGB,
                red: Double((rgb >> 16) & 0xFF) / 255,
                green: Double((rgb >> 8) & 0xFF) / 255,
                blue: Double(rgb & 0xFF) / 255,
                opacity: 1
            )
        }
    }

    /// "IPHONE · IPAD · MAC" capsule at the top of the paywall.
    struct DeviceFamilyChip: View {
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let isDark = colorScheme == .dark
            let paper = OnboardingPaperPalette(colorScheme: colorScheme)
            Text(verbatim: "IPHONE · IPAD · MAC")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(paper.subtitle)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        isDark
                            ? Color.white.opacity(0.07)
                            : paper.paper.opacity(0.85)
                    )
                )
                .overlay(
                    Capsule().stroke(
                        OnboardingPaperPalette.rule.opacity(isDark ? 0.25 : 0.45),
                        lineWidth: 1
                    )
                )
        }
    }

    /// Title and SF Symbol for a Pro feature id from `OnboardingFeaturesService`; nil for ids this build doesn't show.
    func proFeatureLabel(_ id: String) -> (LocalizedStringKey, String)? {
        switch id {
        case "live_speech": ("Live speech translation", "mic")
        case "unlimited_translations": ("Unlimited translations", "text.alignleft")
        case "premium_models": ("Premium AI models", "sparkles")
        case "speaker_identification": ("Distinguish speakers in past recordings", "person.2")
        case "email_support": ("We reply to every feedback email within 24 hours", "envelope")
        case "cross_device": ("Use Pro on iPhone, iPad, and Mac", "macbook.and.iphone")
        default: nil
        }
    }

    struct ProBenefits: View {
        var experiencedModels: [String] = []
        var unlocked = false
        var spacing: CGFloat = 10
        @State private var features: [OnboardingFeature] = []

        private var featureIDs: [String] {
            let available = features.map(\.id).filter { proFeatureLabel($0) != nil }
            let ids = available.isEmpty ? ["live_speech", "unlimited_translations", "premium_models"] : available
            var benefits = ids.filter { $0 != "speaker_identification" && $0 != "cross_device" && $0 != "email_support" }
            if !experiencedModels.isEmpty {
                benefits.removeAll { $0 == "premium_models" }
                benefits.insert("premium_models", at: 0)
            }
            if let speech = benefits.firstIndex(of: "live_speech") {
                benefits.insert("speaker_identification", at: speech + 1)
            } else {
                benefits.append("speaker_identification")
            }
            return benefits + ["cross_device", "email_support"]
        }

        var body: some View {
            VStack(alignment: .leading, spacing: spacing) {
                ForEach(featureIDs, id: \.self) { id in
                    if let (title, symbol) = proFeatureLabel(id) {
                        let tried = id == "premium_models" && !experiencedModels.isEmpty
                        let names = features.first { $0.id == id }?.models ?? []
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            ProFeatureRow(symbol: symbol, title: title, models: tried ? experiencedModels : names)
                            if unlocked {
                                Spacer(minLength: 0)
                                Image(systemName: "checkmark")
                                    .foregroundStyle(OnboardingPaperPalette.success)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task {
                if features.isEmpty {
                    features = (try? await OnboardingFeaturesService.fetch()) ?? []
                }
            }
        }
    }

    /// One Pro benefit on a receipt: accent symbol, title and the models it covers.
    struct ProFeatureRow: View {
        let symbol: String
        let title: LocalizedStringKey
        let models: [String]

        var body: some View {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(OnboardingPaperPalette.accent)
                    .frame(width: 20, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OnboardingPaperPalette.ink)
                    if !models.isEmpty {
                        Text(verbatim: models.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Receipt

    /// Paper with scalloped tear-off edges, like a till receipt.
    struct ReceiptShape: Shape {
        var scallopTop = true
        var scallopBottom = true

        static let edgeHeight: CGFloat = 8
        private static let period: CGFloat = 12
        private static let radius: CGFloat = 5

        func path(in rect: CGRect) -> Path {
            let period = Self.period
            let radius = Self.radius
            let count = Int((rect.width / period).rounded(.up))
            let samples = 8
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            if scallopTop {
                for index in 0 ..< count {
                    let centerX = rect.minX + period / 2 + CGFloat(index) * period
                    for sample in 0 ... samples {
                        let angle = Double.pi - Double.pi * Double(sample) / Double(samples)
                        let x = min(rect.maxX, centerX + radius * CGFloat(cos(angle)))
                        path.addLine(to: CGPoint(x: x, y: rect.minY + radius * CGFloat(sin(angle))))
                    }
                }
            }
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            if scallopBottom {
                for index in (0 ..< count).reversed() {
                    let centerX = rect.minX + period / 2 + CGFloat(index) * period
                    for sample in 0 ... samples {
                        let angle = Double.pi * Double(sample) / Double(samples)
                        let x = max(rect.minX, min(rect.maxX, centerX + radius * CGFloat(cos(angle))))
                        path.addLine(to: CGPoint(x: x, y: rect.maxY - radius * CGFloat(sin(angle))))
                    }
                }
            }
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }

    struct ReceiptPaper<Content: View>: View {
        let width: CGFloat
        var spacing: CGFloat = 12
        var insets = EdgeInsets(top: 14, leading: 18, bottom: 18, trailing: 18)
        var scallopBottom = true
        var minHeight: CGFloat?
        @ViewBuilder let content: () -> Content

        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let palette = OnboardingPaperPalette(colorScheme: colorScheme)
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(OnboardingPaperPalette.ink)
            .padding(.top, insets.top + ReceiptShape.edgeHeight)
            .padding(.bottom, insets.bottom + (scallopBottom ? ReceiptShape.edgeHeight : 0))
            .padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: minHeight, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .background(
                ReceiptShape(scallopBottom: scallopBottom)
                    .fill(LinearGradient(
                        colors: [.white, palette.paper, palette.paper, Color(rgb: 0xE2D6C6)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .shadow(color: Color(rgb: 0xBCAE98), radius: 0.5, y: 1)
                    .shadow(color: palette.shadow, radius: 4, x: 2, y: 5)
                    .shadow(color: palette.shadow, radius: 16, x: 8, y: 14)
            )
            .environment(\.colorScheme, .light)
        }
    }

    struct ReceiptRule: View {
        var body: some View {
            Line()
                .stroke(OnboardingPaperPalette.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(height: 1)
                .accessibilityHidden(true)
        }

        private struct Line: Shape {
            func path(in rect: CGRect) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                return path
            }
        }
    }

    struct ReceiptHeader<Leading: View, Trailing: View>: View {
        let number: Int
        @ViewBuilder var leading: () -> Leading
        @ViewBuilder var trailing: () -> Trailing

        var body: some View {
            HStack(spacing: 6) {
                leading()
                Spacer(minLength: 0)
                trailing()
                Text(verbatim: String(format: "No. %03d", number))
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(OnboardingPaperPalette.inkSecondary)
            .frame(minHeight: 16)
        }
    }

    extension ReceiptHeader where Trailing == EmptyView {
        init(number: Int, @ViewBuilder leading: @escaping () -> Leading) {
            self.init(number: number, leading: leading, trailing: { EmptyView() })
        }
    }

    extension ReceiptHeader where Leading == EmptyView, Trailing == EmptyView {
        init(number: Int) {
            self.init(number: number, leading: { EmptyView() }, trailing: { EmptyView() })
        }
    }

    /// Rotated outline label that slaps onto the receipt when something lands.
    struct ReceiptStamp: View {
        let title: LocalizedStringKey
        var delay: Duration = .milliseconds(420)

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var landed = false
        @State private var pressing = false

        var body: some View {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .tracking(0.9)
                .foregroundStyle(OnboardingPaperPalette.success)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(rgb: 0xFBF8F1).opacity(0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(OnboardingPaperPalette.success, lineWidth: 2)
                )
                .opacity(landed || reduceMotion ? 1 : 0)
                .overlay {
                    if !reduceMotion {
                        Image("OnboardingStamp")
                            .shadow(color: .black.opacity(0.3), radius: pressing ? 3 : 14, x: 3, y: pressing ? 4 : 24)
                            .scaleEffect(pressing ? 1 : 1.38, anchor: .bottom)
                            .offset(y: pressing ? -31 : -108)
                            .opacity(pressing ? 1 : 0)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .rotationEffect(.degrees(-8))
                .task(id: reduceMotion) {
                    pressing = false
                    guard !reduceMotion, !landed,
                          (try? await Task.sleep(for: delay)) != nil else { return }
                    withAnimation(.easeIn(duration: 0.28)) { pressing = true }
                    guard (try? await Task.sleep(for: .milliseconds(280))) != nil else { return }
                    landed = true
                    guard (try? await Task.sleep(for: .milliseconds(130))) != nil else { return }
                    withAnimation(.easeOut(duration: 0.32)) { pressing = false }
                }
                .sensoryFeedback(.success, trigger: landed)
        }
    }

    struct ReceiptPrinter: View {
        var body: some View {
            Image("OnboardingPrinter")
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 356)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 4)
                .shadow(color: Color(rgb: 0x582509).opacity(0.24), radius: 13, y: 12)
                .accessibilityHidden(true)
        }
    }

    struct PaperFeed: ViewModifier {
        static let stampDelay: Duration = .milliseconds(1720)

        private struct Step {
            let pause: Duration
            let duration: Double
            let progress: Double
            let linear: Bool
        }

        private static let steps: [Step] = [
            Step(pause: .milliseconds(320), duration: 0.18, progress: 0.14, linear: false),
            Step(pause: .milliseconds(250), duration: 0.20, progress: 0.34, linear: true),
            Step(pause: .milliseconds(250), duration: 0.20, progress: 0.55, linear: true),
            Step(pause: .milliseconds(250), duration: 0.20, progress: 0.76, linear: true),
            Step(pause: .milliseconds(250), duration: 0.18, progress: 0.91, linear: true),
            Step(pause: .milliseconds(230), duration: 0.15, progress: 1.00, linear: false),
        ]

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var progress = 0.0
        @State private var feedTick = 0

        func body(content: Content) -> some View {
            let feed = reduceMotion ? 1 : progress
            content
                .visualEffect { paper, geometry in
                    paper.offset(y: geometry.size.height * (1 - feed))
                }
                .padding(.horizontal, 32)
                .padding(.top, 24)
                .clipped()
                .padding(.horizontal, -32)
                .padding(.top, -24)
                .task(id: reduceMotion) {
                    guard !reduceMotion, progress < 1 else { return }
                    for step in Self.steps {
                        guard (try? await Task.sleep(for: step.pause)) != nil else { return }
                        let animation: Animation = step.linear
                            ? .linear(duration: step.duration)
                            : .easeOut(duration: step.duration)
                        withAnimation(animation) { progress = step.progress }
                        feedTick += 1
                    }
                }
                .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.32), trigger: feedTick) { _, count in
                    count > 0 && !reduceMotion
                }
        }
    }

    // MARK: - Typewriter

    /// Intro hero: a typewriter feeding a receipt that types out a translation.
    struct TypewriterHero: View {
        static let size = CGSize(width: 360, height: 460)

        private static let lines = ["Hi, how are you?", "Hey, how are you?", "How’s it going?"]
        @State private var row = 0
        @State private var column = 0
        @State private var feedOffset: CGFloat = 218
        @State private var key: Character?
        @State private var spoolAngle = 0.0
        @State private var seated = false
        @State private var carriageTick = 0
        @State private var keystrokeTick = 0
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private func printReceipt() async throws {
            key = nil
            spoolAngle = 0
            row = 0
            column = 0
            feedOffset = 218
            guard !reduceMotion else { return }
            withAnimation(.spring(duration: 0.52, bounce: 0.22)) { seated = true }
            try await Task.sleep(for: .milliseconds(320))
            let clock = ContinuousClock()
            var lastKeystrokeHaptic: ContinuousClock.Instant?
            for (index, line) in Self.lines.enumerated() {
                withAnimation(.smooth(duration: 0.32)) {
                    row = index
                    column = 0
                    feedOffset = CGFloat(2 - index) * 34
                }
                carriageTick += 1
                try await Task.sleep(for: .milliseconds(340))
                for (position, character) in line.enumerated() {
                    key = character
                    try await Task.sleep(for: .milliseconds(24))
                    column = position + 1
                    withAnimation(.linear(duration: 0.065)) { spoolAngle += 9 }
                    if !character.isWhitespace {
                        let now = clock.now
                        if lastKeystrokeHaptic.map({ $0.duration(to: now) >= .milliseconds(120) }) ?? true {
                            keystrokeTick += 1
                            lastKeystrokeHaptic = now
                        }
                    }
                    try await Task.sleep(for: .milliseconds(30))
                    key = nil
                    try await Task.sleep(for: .milliseconds(character == "," ? 96 : 18))
                }
            }
        }

        var body: some View {
            let progress = Double(column) / Double(Self.lines[row].count)
            let ready = seated || reduceMotion
            VStack(spacing: -36) {
                paperWindow
                    .offset(x: reduceMotion ? 0 : 8 - 16 * progress)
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
            .accessibilityElement(children: .ignore)
            .task(id: reduceMotion) { try? await printReceipt() }
            .sensoryFeedback(.impact(weight: .light, intensity: 0.45), trigger: seated) { _, isSeated in
                isSeated && !reduceMotion
            }
            .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.42), trigger: carriageTick) { _, count in
                count > 0 && !reduceMotion
            }
            .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.35), trigger: keystrokeTick) { _, count in
                count > 0 && !reduceMotion
            }
            .accessibilityLabel(Text("A typewriter types English translations of a Spanish greeting from several AI models."))
        }

        private static let paperWindowHeight: CGFloat = 238

        private var paperWindow: some View {
            ReceiptPaper(
                width: 260,
                spacing: 11,
                insets: EdgeInsets(top: 14, leading: 20, bottom: 18, trailing: 20),
                scallopBottom: false,
                minHeight: Self.paperWindowHeight
            ) {
                Text(verbatim: "Hola, ¿cómo estás?")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                ReceiptRule()
                HStack {
                    Text(verbatim: "Español → English")
                    Spacer(minLength: 0)
                    Text(verbatim: "No. 001")
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                ForEach(Self.lines.indices, id: \.self) { index in
                    let line = Self.lines[index]
                    let visible = reduceMotion || index < row ? line.count : index == row ? column : 0
                    modelLine(["GPT", "GEMINI", "DEEPSEEK"][index]) {
                        HStack(spacing: 1) {
                            Text(verbatim: String(line.prefix(visible)))
                            if !reduceMotion, index == row, visible < line.count {
                                Rectangle()
                                    .fill(OnboardingPaperPalette.accent)
                                    .frame(width: 2, height: 16)
                            }
                        }
                    }
                    .opacity(reduceMotion || index <= row ? 1 : 0)
                }
                ReceiptRule()
                HStack {
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(OnboardingPaperPalette.success)
                        .opacity(reduceMotion || (row == 2 && column == Self.lines[2].count) ? 1 : 0)
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OnboardingPaperPalette.inkSecondary)
            }
            .offset(y: reduceMotion ? 0 : feedOffset)
            .padding(.horizontal, 26)
            .frame(height: Self.paperWindowHeight, alignment: .bottom)
            .clipped()
        }

        private func modelLine(_ name: String, @ViewBuilder translation: () -> some View) -> some View {
            HStack(spacing: 10) {
                Text(verbatim: name)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                translation()
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 22)
        }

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
            .rotationEffect(.degrees(spoolAngle))
            .scaleEffect(x: 1, y: 0.62)
        }

        private func keyRow(_ letters: String, y centerY: CGFloat) -> some View {
            HStack(spacing: 0) {
                ForEach(Array(letters), id: \.self) { letter in
                    let pressed = key?.lowercased() == String(letter)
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

    enum OnboardingNetworkError {
        static func isConnectivityError(_ error: Error?) -> Bool {
            guard let error else { return false }
            if let urlError = error as? URLError {
                return isConnectivityCode(urlError.code)
            }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain {
                return isConnectivityCode(URLError.Code(rawValue: nsError.code))
            }
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
                return isConnectivityError(underlying)
            }
            return false
        }

        static func userFacingMessage(for error: Error?, fallback: String) -> String {
            guard let error else { return fallback }
            if isConnectivityError(error) {
                return String(localized: "Network error. Please try again.")
            }
            return error.localizedDescription
        }

        private static func isConnectivityCode(_ code: URLError.Code) -> Bool {
            switch code {
            case .notConnectedToInternet,
                 .networkConnectionLost,
                 .timedOut,
                 .cannotFindHost,
                 .cannotConnectToHost,
                 .dataNotAllowed,
                 .internationalRoamingOff,
                 .dnsLookupFailed,
                 .callIsActive:
                true
            default:
                false
            }
        }
    }

    struct OnboardingInlineRecoveryView: View {
        let message: String
        var accent: Color = OnboardingPaperPalette.accent
        var alignment: HorizontalAlignment = .center
        var showsOpenSettings: Bool = false
        var onPaper: Bool = true
        let onRetry: () -> Void
        let onOpenSettings: () -> Void

        @Environment(\.colorScheme) private var colorScheme

        private var secondaryInk: Color {
            onPaper ? OnboardingPaperPalette.inkSecondary : OnboardingPaperPalette(colorScheme: colorScheme).subtitle
        }

        private var secondarySurface: Color {
            onPaper
                ? OnboardingPaperPalette.ink.opacity(0.07)
                : OnboardingPaperPalette(colorScheme: colorScheme).title.opacity(0.08)
        }

        var body: some View {
            VStack(alignment: alignment, spacing: 10) {
                Text(verbatim: message)
                    .font(.footnote)
                    .foregroundStyle(secondaryInk)
                    .multilineTextAlignment(alignment == .leading ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        actionButtons
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    VStack(alignment: alignment, spacing: 8) {
                        actionButtons
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
        }

        @ViewBuilder
        private var actionButtons: some View {
            Button(action: onRetry) {
                Label("Retry", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(accent.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)

            if showsOpenSettings {
                Button(action: onOpenSettings) {
                    Text("Open Settings")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(secondaryInk)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(secondarySurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    struct ActionSampler: View {
        static let input = "Can you send me the files before the meeting start?"

        enum Output {
            case success(String)
            case failure(String, isConnectivityError: Bool = false)

            init(_ result: ModelExecutionResult?) {
                switch result?.response {
                case let .success(text):
                    let pairs = result?.sentencePairs.map(\.translation).joined(separator: "\n") ?? ""
                    let output = (pairs.isEmpty ? text : pairs).trimmingCharacters(in: .whitespacesAndNewlines)
                    self = output.isEmpty ? .failure(String(localized: "No response")) : .success(output)
                case let .failure(error):
                    let isConnectivity = OnboardingNetworkError.isConnectivityError(error)
                    self = .failure(
                        OnboardingNetworkError.userFacingMessage(
                            for: error,
                            fallback: String(localized: "No response")
                        ),
                        isConnectivityError: isConnectivity
                    )
                case nil:
                    self = .failure(String(localized: "No response"))
                }
            }
        }

        struct Preview {
            var action: ActionConfig?
            var result: Output?
            var requestID: UUID?
            var selection: Sample? = .polish

            mutating func run(_ action: ActionConfig) {
                self.action = action
                selection = nil
                result = nil
                requestID = UUID()
            }
        }

        enum Sample: CaseIterable {
            case grammar, polish, simplify

            var title: LocalizedStringKey {
                switch self {
                case .grammar: "Grammar Check"
                case .polish: "Polish"
                case .simplify: "Simplify"
                }
            }

            var icon: String {
                switch self {
                case .grammar: "checkmark.circle"
                case .polish: "wand.and.stars"
                case .simplify: "text.alignleft"
                }
            }

            var result: String {
                switch self {
                case .grammar: "Can you send me the files before the meeting starts?"
                case .polish: "Could you please share the files ahead of our meeting?"
                case .simplify: "Send me the files before we meet."
                }
            }
        }

        @Binding var preview: Preview
        let onOpenSettings: () -> Void
        @State private var creating = false
        @State private var pointing = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        private let violet = Color(rgb: 0x675293)

        var body: some View {
            ReceiptPaper(
                width: 308,
                spacing: 16,
                insets: EdgeInsets(top: 14, leading: 18, bottom: 28, trailing: 18)
            ) {
                ReceiptHeader(number: 3) {
                    Image(systemName: "command")
                }
                ReceiptRule()
                Text(verbatim: Self.input)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(OnboardingPaperPalette.inkSecondary)
                if let sample = preview.selection {
                    Label(sample.title, systemImage: sample.icon)
                        .font(.subheadline.bold())
                        .foregroundStyle(violet)
                    Text(verbatim: sample.result)
                        .font(.system(.body, design: .serif))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 64, alignment: .topLeading)
                        .id(sample)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 6)))
                } else if let action = preview.action {
                    Label(action.name, systemImage: "wand.and.stars")
                        .font(.subheadline.bold())
                        .foregroundStyle(violet)
                    customResult(action)
                        .frame(minHeight: 64, alignment: .topLeading)
                }
                ReceiptRule()
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Sample.allCases, id: \.self) { sample in
                        let selected = preview.selection == sample
                        Button {
                            withAnimation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.35, bounce: 0.22)) {
                                preview.selection = sample
                            }
                        } label: {
                            VStack(spacing: 13) {
                                Image(systemName: sample.icon)
                                    .font(.title2)
                                    .frame(maxWidth: .infinity, minHeight: 52)
                                    .foregroundStyle(selected ? .white : violet)
                                    .background {
                                        let shape = RoundedRectangle(cornerRadius: 13)
                                        shape.fill((selected ? violet : Color.white).gradient)
                                            .overlay(shape.stroke(.white.opacity(0.4), lineWidth: 1))
                                            .background {
                                                shape.fill(selected ? Color(rgb: 0x382B5F) : Color(rgb: 0xCEC5B7))
                                                    .offset(y: selected ? 2 : 6)
                                            }
                                            .shadow(color: .black.opacity(0.19), radius: selected ? 1 : 4, y: selected ? 2 : 6)
                                    }
                                    .offset(y: selected && !reduceMotion ? 4 : 0)
                                Text(sample.title)
                                    .font(.caption.weight(.medium))
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                if let action = preview.action {
                    let selected = preview.selection == nil
                    Button {
                        withAnimation(.easeOut(duration: 0.22)) { preview.selection = nil }
                    } label: {
                        Label(action.name, systemImage: selected ? "checkmark.circle.fill" : "wand.and.stars")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? .white : violet)
                            .background(selected ? violet : violet.opacity(0.1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                } else {
                    Button { creating = true } label: {
                        Label("New Action", systemImage: "plus")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 36)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(violet.opacity(0.1), in: Capsule())
                    }
                    .foregroundStyle(violet)
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "hand.point.up.left.fill")
                            .font(.title2)
                            .foregroundStyle(violet)
                            .shadow(color: violet.opacity(0.22), radius: 2, y: 2)
                            .scaleEffect(pointing ? 0.86 : 1, anchor: .topLeading)
                            .offset(x: pointing ? -20 : -14, y: pointing ? -3 : 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .task(id: reduceMotion) {
                        pointing = false
                        guard !reduceMotion else { return }
                        for _ in 0 ..< 3 {
                            guard (try? await Task.sleep(for: .milliseconds(750))) != nil else { return }
                            withAnimation(.easeInOut(duration: 0.24)) { pointing = true }
                            guard (try? await Task.sleep(for: .milliseconds(320))) != nil else { return }
                            withAnimation(.spring(duration: 0.32)) { pointing = false }
                        }
                    }
                }
            }
            .sensoryFeedback(.selection, trigger: preview.selection)
            .sheet(isPresented: $creating) {
                ActionDetailView(
                    action: nil,
                    configurationStore: .shared,
                    starter: (
                        name: String(localized: "Polite rewrite"),
                        prompt: String(
                            localized: "Rewrite {text} politely. Keep the meaning and language. Return only the rewrite."
                        )
                    )
                ) { action in
                    preview.run(action)
                }
            }
        }

        @ViewBuilder
        private func customResult(_ action: ActionConfig) -> some View {
            switch preview.result {
            case let .success(text):
                Text(verbatim: text)
                    .font(.system(.body, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
            case let .failure(message, isConnectivityError):
                OnboardingInlineRecoveryView(
                    message: message,
                    accent: violet,
                    alignment: .leading,
                    showsOpenSettings: isConnectivityError,
                    onRetry: { preview.run(action) },
                    onOpenSettings: onOpenSettings
                )
            case nil:
                ProgressView()
                    .tint(violet)
                    .frame(maxWidth: .infinity)
            }
        }
    }
#endif

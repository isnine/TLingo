//
//  SidebarLayoutView.swift
//  TLingo
//
//  Created by Codex on 2026/03/27.
//

import ShareCore
import SwiftUI

private let sidebarHistoryPageSize = 5

private enum SidebarHistoryKind: CaseIterable, Identifiable {
    case text
    case chat
    case realtime

    var id: Self {
        self
    }

    var sortOrder: Int {
        switch self {
        case .text: 0
        case .chat: 1
        case .realtime: 2
        }
    }
}

private func sidebarHistorySectionOrder(
    textRecords: [TranslationRecord],
    chatRecords: [TranslationRecord],
    realtimeRecords: [TranslationRecord]
) -> [SidebarHistoryKind] {
    func latestTimestamp(for kind: SidebarHistoryKind) -> Date? {
        switch kind {
        case .text:
            return textRecords.first?.timestamp
        case .chat:
            return chatRecords.first?.timestamp
        case .realtime:
            return realtimeRecords.first?.timestamp
        }
    }

    return SidebarHistoryKind.allCases.sorted { lhs, rhs in
        switch (latestTimestamp(for: lhs), latestTimestamp(for: rhs)) {
        case let (lhsTimestamp?, rhsTimestamp?):
            return lhsTimestamp == rhsTimestamp ? lhs.sortOrder < rhs.sortOrder : lhsTimestamp > rhsTimestamp
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.none, .none):
            return lhs.sortOrder < rhs.sortOrder
        }
    }
}

private let sidebarPrimaryTabs: [RootTabView.TabItem] = [.home, .realtime]

/// Actions and Models are reached from Home ("…" button) and Settings respectively,
/// mirroring the iPhone layout — not as top-level sidebar tabs.
private var sidebarSecondaryTabs: [RootTabView.TabItem] {
    [.vocabulary, .settings] + (RootTabView.isDebugTabVisible ? [.debug] : [])
}

private struct HistorySidebarLabel: View {
    let record: TranslationRecord

    var body: some View {
        let session = record.realtimeSession
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(session?.displayTitle(fallback: record.sourceText) ?? record.sourceText)
                    .lineLimit(1)
                if let session {
                    Text("\(session.startedAt.formatted(.dateTime.month(.abbreviated).day())) · \(session.clockDurationLabel)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
    }
}

@MainActor
func conversationSession(for record: TranslationRecord) -> ConversationSession {
    let cachedModels = (ModelsService.shared.getCachedModels() ?? []).filter { !$0.isDirectTranslation }
    let recordResults = record.modelResults
    let recordModels = recordResults
        .filter {
            !ModelConfig.isDirectTranslationID($0.modelID)
                && !ModelConfig.isFoundationModelID($0.modelID)
        }
        .map { result in
            cachedModels.first { $0.id == result.modelID } ?? ModelConfig(
                id: result.modelID,
                displayName: result.modelDisplayName.isEmpty ? result.modelID : result.modelDisplayName
            )
        }
    var availableModels: [ModelConfig] = []
    for model in recordModels + cachedModels {
        guard !availableModels.contains(where: { $0.id == model.id }) else { continue }
        availableModels.append(model)
    }
    let model = availableModels.first ?? ModelConfig.nanoModel
    // Each of these properties decodes stored JSON, so read them once.
    let storedMessages = record.conversationMessages
    let messages = storedMessages.isEmpty
        ? [ChatMessage(role: "user", content: record.sourceText)]
        + recordResults.map { ChatMessage(role: "assistant", content: $0.resultText) }
        : storedMessages
    return ConversationSession(
        id: record.requestID,
        model: model,
        action: ActionConfig(name: "Chat", prompt: ""),
        availableModels: availableModels.isEmpty ? [model] : availableModels,
        messages: messages
    )
}

/// Text, chat and realtime history sections, the most recently used kind first; shared by the Mac and iPad sidebars.
private struct SidebarHistorySections<SelectionValue: Hashable>: View {
    let records: [TranslationRecord]
    @Binding var visibleTextCount: Int
    @Binding var visibleChatCount: Int
    @Binding var visibleRealtimeCount: Int
    let tag: (UUID) -> SelectionValue

    var body: some View {
        var seenTextSources = Set<String>()
        // Repeated runs of the same text show once; the newest record stays selectable.
        let textRecords = records.filter {
            !$0.isRealtimeRecord && !$0.isConversation && seenTextSources.insert($0.sourceText).inserted
        }
        let chatRecords = records.filter { !$0.isRealtimeRecord && $0.isConversation }
        let realtimeRecords = records.filter { $0.isRealtimeRecord }
        let order = sidebarHistorySectionOrder(
            textRecords: textRecords,
            chatRecords: chatRecords,
            realtimeRecords: realtimeRecords
        )

        ForEach(order) { kind in
            switch kind {
            case .text:
                SidebarHistorySection(
                    title: "Text Translation",
                    records: textRecords,
                    visibleCount: visibleTextCount,
                    tag: tag
                ) { visibleTextCount += sidebarHistoryPageSize }
            case .chat:
                SidebarHistorySection(
                    title: "Chat",
                    records: chatRecords,
                    visibleCount: visibleChatCount,
                    tag: tag
                ) { visibleChatCount += sidebarHistoryPageSize }
            case .realtime:
                SidebarHistorySection(
                    title: "Realtime Translation",
                    records: realtimeRecords,
                    visibleCount: visibleRealtimeCount,
                    tag: tag
                ) { visibleRealtimeCount += sidebarHistoryPageSize }
            }
        }
    }
}

private struct SidebarHistorySection<SelectionValue: Hashable>: View {
    let title: LocalizedStringKey
    let records: [TranslationRecord]
    let visibleCount: Int
    let tag: (UUID) -> SelectionValue
    let onShowMore: () -> Void

    var body: some View {
        if !records.isEmpty {
            Section {
                ForEach(records.prefix(visibleCount)) { record in
                    HistorySidebarLabel(record: record).tag(tag(record.id))
                }

                if records.count > visibleCount {
                    Button(action: onShowMore) {
                        Label("Show More", systemImage: "chevron.down")
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text(title)
            }
        }
    }
}

#if os(macOS)

    // MARK: - Sidebar Selection

    enum SidebarSelection: Hashable {
        case tab(RootTabView.TabItem)
        case historyRecord(UUID)
    }

    // MARK: - SidebarLayoutView

    struct SidebarLayoutView: View {
        @Environment(\.colorScheme) private var colorScheme
        @State private var selection: SidebarSelection?
        @State private var columnVisibility: NavigationSplitViewVisibility
        @State private var historyRecords: [TranslationRecord] = []
        @State private var historyRefreshTask: Task<Void, Never>?
        @State private var visibleTextHistoryCount = sidebarHistoryPageSize
        @State private var visibleChatHistoryCount = sidebarHistoryPageSize
        @State private var visibleRealtimeHistoryCount = sidebarHistoryPageSize
        @State private var showActions = false
        @State private var showFeaturePaywall = false
        // Not observed: high-frequency caption updates must not invalidate the root view.
        private let realtimeStore = RealtimeSessionStore.shared
        @ObservedObject private var configStore: AppConfigurationStore
        @ObservedObject private var preferences = AppPreferences.shared

        init(initialTab: RootTabView.TabItem, configStore: AppConfigurationStore) {
            let scene = MacSnapshotScene.current()
            _columnVisibility = State(initialValue: scene?.showsSidebar == false ? .detailOnly : .all)
            if let scene {
                let records = MacSnapshotData.historyRecords()
                _historyRecords = State(initialValue: records)
                if scene == .historyChat, let record = records.first {
                    _selection = State(initialValue: .historyRecord(record.id))
                } else {
                    _selection = State(initialValue: .tab(initialTab))
                }
            } else {
                _selection = State(initialValue: .tab(initialTab))
            }
            self.configStore = configStore
        }

        @ThemeColors private var colors: AppColorPalette

        private let sidebarCardInset: CGFloat = 8
        private let sidebarCardShape = ConcentricRectangle(corners: .concentric(minimum: 12), isUniform: true)

        var body: some View {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                List(selection: $selection) {
                    Section {
                        ForEach(sidebarPrimaryTabs) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .tag(SidebarSelection.tab(item))
                        }
                        Divider()
                        ForEach(sidebarSecondaryTabs) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .tag(SidebarSelection.tab(item))
                        }
                    }

                    SidebarHistorySections(
                        records: historyRecords,
                        visibleTextCount: $visibleTextHistoryCount,
                        visibleChatCount: $visibleChatHistoryCount,
                        visibleRealtimeCount: $visibleRealtimeHistoryCount,
                        tag: SidebarSelection.historyRecord
                    )
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200)
                .navigationTitle("TLingo")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    PremiumSidebarFooter()
                        .frame(height: 72)
                        .clipShape(sidebarCardShape)
                        .padding([.horizontal, .bottom], sidebarCardInset)
                }
                .listItemTint(colors.accent)
                // Deeper paper card inset on the paper ground, concentric with the window corners.
                .background {
                    ZStack {
                        // Same ground as the detail column so the gutter around the card reads as one layer.
                        colors.background
                        sidebarCardShape
                            .fill(colors.sidebarBackground)
                            .padding(sidebarCardInset)
                    }
                    .ignoresSafeArea()
                }
            } detail: {
                contentView(for: selection ?? .tab(.home))
                    .realtimeSavedNotice(store: realtimeStore) { requestID in
                        refreshHistory()
                        if let record = historyRecords.first(where: { $0.requestID == requestID }) {
                            selection = .historyRecord(record.id)
                        }
                    }
            }
            // Let each column's own ground run under the titlebar instead of one grey band.
            .toolbarBackground(.hidden, for: .windowToolbar)
            .onAppear {
                refreshHistory()
            }
            .onReceive(NotificationCenter.default.publisher(for: .translationRecordSaved)) { _ in
                historyRefreshTask?.cancel()
                historyRefreshTask = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    refreshHistory()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepLinkRealtimeRequested)) { _ in
                showActions = false
                selection = .tab(.realtime)
            }
            .homeInputDestination {
                showActions = false
                showFeaturePaywall = false
                selection = .tab(.home)
            }
            .sheet(isPresented: $showFeaturePaywall) {
                PaywallView(context: .featureLocked)
            }
            .whatsNewPresentation {
                showActions || showFeaturePaywall
            }
        }

        @ViewBuilder
        private func contentView(for selection: SidebarSelection) -> some View {
            switch selection {
            case let .tab(tab):
                tabContentView(for: tab)
            case let .historyRecord(id):
                if let record = historyRecords.first(where: { $0.id == id }) {
                    if record.isConversation {
                        ConversationContentView(
                            session: conversationSession(for: record),
                            onPremiumRequired: {
                                showFeaturePaywall = true
                            },
                            backgroundColor: colors.background
                        )
                        .id(record.id)
                    } else {
                        HistoryRecordDetailView(record: record)
                    }
                } else {
                    ContentUnavailableView("Record Not Found", systemImage: "clock.arrow.circlepath")
                }
            }
        }

        @ViewBuilder
        private func tabContentView(for tab: RootTabView.TabItem) -> some View {
            switch tab {
            case .home:
                homeTabContent
            case .history:
                let _ = assertionFailure("History tab should not appear in macOS sidebar")
                EmptyView()
            case .vocabulary:
                NavigationStack {
                    VocabularyView()
                }
            case .actions:
                ActionsView(configurationStore: configStore)
            case .models:
                ModelsView()
            case .realtime:
                RealtimeView(store: realtimeStore)
            case .settings:
                SettingsView(configStore: configStore)
            case .debug:
                NetworkDebugView()
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(colors.background.ignoresSafeArea())
            }
        }

        @ViewBuilder
        private var homeTabContent: some View {
            let content = HomeView(context: nil, onManageActionsTap: { showActions = true }, onPremiumRequired: {
                showFeaturePaywall = true
            })
            .sheet(isPresented: $showActions) {
                ActionsView(configurationStore: configStore, embedsInNavigationStack: true) {
                    showActions = false
                }
                .actionsSheetPresentation()
            }

            content
        }

        private func refreshHistory() {
            guard MacSnapshotScene.current() == nil else { return }
            let cutoff = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
            historyRecords = TranslationHistoryService.shared.fetchSince(cutoff)
        }
    }

#else

    // MARK: - SidebarLayoutView (iOS)

    struct SidebarLayoutView: View {
        private enum Selection: Hashable {
            case tab(RootTabView.TabItem)
            case historyRecord(UUID)
        }

        @State private var selection: Selection?
        @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
        @State private var historyRecords: [TranslationRecord] = []
        @State private var historyRefreshTask: Task<Void, Never>?
        @State private var visibleTextHistoryCount = sidebarHistoryPageSize
        @State private var visibleChatHistoryCount = sidebarHistoryPageSize
        @State private var visibleRealtimeHistoryCount = sidebarHistoryPageSize
        @State private var showActions = false
        // Not observed: high-frequency caption updates must not invalidate the root view.
        private let realtimeStore = RealtimeSessionStore.shared
        private let homeViewModel: HomeViewModel
        @ObservedObject private var realtimeControlModel: RealtimeControlModel
        @ObservedObject private var configStore: AppConfigurationStore
        @ObservedObject private var preferences = AppPreferences.shared
        @ObservedObject private var offerWindow = LifetimeOfferWindow.shared
        @ObservedObject private var storeManager = StoreManager.shared
        @ObservedObject private var entitlement = Entitlement.shared
        @State private var presentedPaywallContext: PaywallPresentationContext?

        private var showsGlobalOfferPill: Bool {
            !entitlement.isPro
                && offerWindow.isActive(isPremium: entitlement.isPro)
                && storeManager.lifetimeExitOfferProduct != nil
        }

        init(
            initialTab: RootTabView.TabItem,
            configStore: AppConfigurationStore,
            homeViewModel: HomeViewModel,
            realtimeControlModel: RealtimeControlModel
        ) {
            _selection = State(initialValue: .tab(initialTab))
            self.configStore = configStore
            self.homeViewModel = homeViewModel
            self.realtimeControlModel = realtimeControlModel
        }

        private var sidebarRevealAction: (() -> Void)? {
            guard columnVisibility == .detailOnly else { return nil }
            return { showSidebar() }
        }

        var body: some View {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                List(selection: $selection) {
                    Section {
                        ForEach(sidebarPrimaryTabs) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .tag(Selection.tab(item))
                        }
                        Divider()
                        ForEach(sidebarSecondaryTabs) { item in
                            Label(item.title, systemImage: item.systemImage)
                                .tag(Selection.tab(item))
                        }
                    }

                    SidebarHistorySections(
                        records: historyRecords,
                        visibleTextCount: $visibleTextHistoryCount,
                        visibleChatCount: $visibleChatHistoryCount,
                        visibleRealtimeCount: $visibleRealtimeHistoryCount,
                        tag: Selection.historyRecord
                    )
                }
                .listStyle(.sidebar)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200)
                .navigationTitle("TLingo")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    PremiumSidebarFooter()
                        .frame(height: 72)
                }
            } detail: {
                let currentSelection = selection ?? .tab(.home)
                contentView(for: currentSelection)
                    .realtimeSavedNotice(store: realtimeStore) { requestID in
                        refreshHistory()
                        if let record = historyRecords.first(where: { $0.requestID == requestID }) {
                            selection = .historyRecord(record.id)
                        }
                    }
                    .toolbar {
                        if shouldShowNavigationBarSidebarButton(for: currentSelection) {
                            ToolbarItem(placement: .topBarLeading) {
                                sidebarRevealButton
                            }
                        }
                        if showsGlobalOfferPill, currentSelection == .tab(.home) {
                            ToolbarItem(placement: .topBarTrailing) {
                                LifetimeOfferNavPill {
                                    presentedPaywallContext = .lifetimeExitOffer
                                }
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }
                    }
            }
            .onAppear {
                refreshHistory()
            }
            .onReceive(NotificationCenter.default.publisher(for: .translationRecordSaved)) { _ in
                historyRefreshTask?.cancel()
                historyRefreshTask = Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    refreshHistory()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .deepLinkRealtimeRequested)) { notification in
                showActions = false
                selection = .tab(.realtime)
                realtimeControlModel.handleRealtimeDeepLink(notification)
            }
            .homeInputDestination {
                showActions = false
                presentedPaywallContext = nil
                selection = .tab(.home)
            }
            .sheet(isPresented: $showActions) {
                ActionsView(configurationStore: configStore, embedsInNavigationStack: true) {
                    showActions = false
                }
                .actionsSheetPresentation()
            }
            .firstRunOnboardingPresentation {
                showActions || presentedPaywallContext != nil
            }
            .sheet(item: $presentedPaywallContext) { paywallContext in
                PaywallView(
                    context: paywallContext,
                    prioritizeLifetime: paywallContext == .lifetimeExitOffer
                )
            }
            .whatsNewPresentation {
                showActions || presentedPaywallContext != nil
            }
        }

        private var sidebarRevealButton: some View {
            Button(action: showSidebar) {
                Image(systemName: "sidebar.left")
            }
            .accessibilityLabel("Show Sidebar")
            .accessibilityIdentifier("ipad_show_sidebar_button")
        }

        @ViewBuilder
        private func contentView(for selection: Selection) -> some View {
            switch selection {
            case let .tab(tab):
                tabContentView(for: tab)
            case let .historyRecord(id):
                if let record = historyRecords.first(where: { $0.id == id }) {
                    if record.isConversation {
                        ConversationContentView(
                            session: conversationSession(for: record),
                            onPremiumRequired: {
                                presentedPaywallContext = .featureLocked
                            }
                        )
                        .id(record.id)
                    } else {
                        HistoryRecordDetailView(record: record)
                    }
                } else {
                    ContentUnavailableView("Record Not Found", systemImage: "clock.arrow.circlepath")
                }
            }
        }

        @ViewBuilder
        private func tabContentView(for tab: RootTabView.TabItem) -> some View {
            switch tab {
            case .home:
                HomeView(
                    context: nil,
                    usesNativeNavigationHeader: true,
                    onManageActionsTap: {
                        showActions = true
                    },
                    onShowSidebarTap: sidebarRevealAction,
                    onPremiumRequired: {
                        presentedPaywallContext = .featureLocked
                    },
                    viewModel: homeViewModel
                )
            case .history:
                HistoryView()
            case .vocabulary:
                NavigationStack {
                    VocabularyView()
                }
            case .actions:
                ActionsView(configurationStore: configStore)
            case .models:
                ModelsView()
            case .realtime:
                RealtimeView(
                    store: realtimeStore,
                    controlModel: realtimeControlModel,
                    onShowSidebarTap: sidebarRevealAction
                )
            case .settings:
                SettingsView(configStore: configStore, onShowSidebarTap: sidebarRevealAction)
            case .debug:
                NetworkDebugView()
            }
        }

        private func shouldShowNavigationBarSidebarButton(for selection: Selection) -> Bool {
            guard columnVisibility == .detailOnly else { return false }

            switch selection {
            case .historyRecord:
                return true
            case .tab(.debug):
                return true
            case .tab:
                return false
            }
        }

        private func showSidebar() {
            withAnimation {
                columnVisibility = .all
            }
        }

        private func refreshHistory() {
            let cutoff = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
            historyRecords = TranslationHistoryService.shared.fetchSince(cutoff)
        }
    }

#endif

// MARK: - Premium Footer

private struct PremiumSidebarFooter: View {
    @ObservedObject private var preferences = AppPreferences.shared
    @ObservedObject private var entitlement = Entitlement.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPaywall = false

    private var accentColor: Color {
        preferences.accentTheme.color
    }

    private var fadeGradient: LinearGradient {
        #if canImport(AppKit)
            // Match the sidebar card fill so the fade blends into it.
            let base = AppColors.palette(for: colorScheme).sidebarBackground
        #else
            let base = AppColors.palette(for: colorScheme).background
        #endif
        return LinearGradient(
            stops: [
                .init(color: base.opacity(0), location: 0),
                .init(color: base.opacity(0.85), location: 0.4),
                .init(color: base, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            fadeGradient
                .allowsHitTesting(false)

            if entitlement.isPro {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 13))
                        Text("Premium")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text("Active")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(accentColor)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .tlingoGlassSurface(
                    cornerRadius: 14,
                    tint: accentColor.opacity(0.05)
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            } else {
                Button {
                    showPaywall = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Image(systemName: "crown.fill")
                                .font(.system(size: 13))
                            Text("Upgrade to Premium")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                        }
                        .foregroundStyle(accentColor)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .tlingoGlassSurface(
                        cornerRadius: 14,
                        tint: accentColor.opacity(0.12),
                        interactive: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView()
        }
    }
}

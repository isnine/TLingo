import ShareCore
import SwiftUI

struct CustomWordsView: View {
    @State private var words = RealtimeCustomWords.load()
    @State private var newWord = ""
    @State private var isImporting = false
    @FocusState private var isFieldFocused: Bool

    @ThemeColors private var colors: AppColorPalette

    private var isFull: Bool {
        words.count >= RealtimeCustomWords.maximumCount
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    TextField("Add Word", text: $newWord)
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .focused($isFieldFocused)
                        .submitLabel(.done)
                        .onSubmit(add)
                        .disabled(isFull)
                        .accessibilityIdentifier("custom_words_field")
                    Button("Add", systemImage: "plus.circle.fill", action: add)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .disabled(isFull || newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("custom_words_add_button")
                }
                Button("Import from Vocabulary", systemImage: "bookmark") {
                    isImporting = true
                }
                .disabled(isFull)
                .accessibilityIdentifier("custom_words_import_button")
            } footer: {
                Text("Helps Gemini recognize names and terms.")
            }
            .listRowBackground(colors.cardBackground)

            if !words.isEmpty {
                Section {
                    ForEach(words, id: \.self) { word in
                        Text(verbatim: word)
                            .foregroundStyle(colors.textPrimary)
                            .contextMenu { deleteButton(word) }
                            .swipeActions { deleteButton(word) }
                    }
                } header: {
                    Text(verbatim: "\(words.count.formatted()) / \(RealtimeCustomWords.maximumCount.formatted())")
                }
                .listRowBackground(colors.cardBackground)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.accent)
        .navigationTitle("Custom Words")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .sheet(isPresented: $isImporting) {
                VocabularyImportView(words: words) { terms in
                    update(RealtimeCustomWords.adding(terms, to: words))
                }
            }
    }

    private func deleteButton(_ word: String) -> some View {
        Button("Delete", role: .destructive) {
            update(words.filter { $0 != word })
        }
    }

    private func add() {
        update(RealtimeCustomWords.adding(newWord, to: words))
        newWord = ""
        isFieldFocused = true
    }

    private func update(_ newWords: [String]) {
        withAnimation { words = newWords }
        RealtimeCustomWords.save(newWords)
    }
}

private struct VocabularyImportView: View {
    let words: [String]
    let onImport: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = VocabularyStore.shared
    @State private var selection: Set<String> = []

    @ThemeColors private var colors: AppColorPalette

    /// The same term can be saved once per target language.
    private var terms: [String] {
        var seen: Set<String> = []
        return store.entries.map(\.term).filter { RealtimeCustomWords.isValid($0) && seen.insert($0).inserted }
    }

    private var remainingCount: Int {
        RealtimeCustomWords.maximumCount - words.count
    }

    var body: some View {
        let terms = terms
        let existing = Set(words)
        NavigationStack {
            Group {
                if terms.isEmpty {
                    ContentUnavailableView("No Saved Words", systemImage: "bookmark")
                } else {
                    List {
                        Button("Select All") {
                            selection = Set(terms.filter { !existing.contains($0) }.prefix(remainingCount))
                        }
                        .disabled(terms.allSatisfy(existing.contains))
                        .listRowBackground(colors.cardBackground)
                        ForEach(terms, id: \.self) { term in
                            row(term, isAdded: existing.contains(term))
                                .listRowBackground(colors.cardBackground)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Vocabulary")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") {
                            onImport(terms.filter(selection.contains))
                            dismiss()
                        }
                        .disabled(selection.isEmpty)
                        .accessibilityIdentifier("custom_words_import_confirm")
                    }
                }
        }
        .tint(colors.accent)
        .onAppear { store.reload() }
        #if os(macOS)
            .frame(minWidth: 400, minHeight: 480)
        #endif
    }

    private func row(_ term: String, isAdded: Bool) -> some View {
        let isSelected = isAdded || selection.contains(term)
        return Button {
            if selection.remove(term) == nil {
                selection.insert(term)
            }
        } label: {
            HStack {
                Text(verbatim: term)
                    .foregroundStyle(isAdded ? colors.textSecondary : colors.textPrimary)
                Spacer()
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected && !isAdded ? colors.accent : colors.textSecondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isAdded || (!isSelected && selection.count >= remainingCount))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

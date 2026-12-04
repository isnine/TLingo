import Foundation
@testable import ShareCore
import Testing

@Suite("Architectural & contract invariants")
struct ArchitecturalInvariantsTests {
    @Test("Single-field output types avoid JSON schema wrappers while multi-field types keep primaryField first")
    func outputTypeStructuredSchemaInvariants() throws {
        #expect(OutputType.translate.structuredOutput == nil)
        #expect(OutputType.diff.structuredOutput == nil)
        #expect(OutputType.markdown.structuredOutput == nil)

        for multiField in [OutputType.grammarCheck, OutputType.sentencePairs] {
            let config = try #require(multiField.structuredOutput)
            let rawSchema = try #require(config.validatedRawJSONSchema)
            let propertiesMatch = try #require(
                rawSchema.range(of: #""properties"\s*:\s*\{"#, options: .regularExpression)
            )
            let afterProperties = rawSchema[propertiesMatch.upperBound...]
            let firstKeyMatch = try #require(
                afterProperties.range(of: #""([^"]+)""#, options: .regularExpression)
            )
            let firstKey = String(afterProperties[firstKeyMatch].dropFirst().dropLast())
            #expect(firstKey == config.primaryField)
        }
    }

    @Test("Built-in actions have unique IDs, non-empty prompts, and distinguish built-ins from custom actions")
    func builtInActionCatalogInvariants() {
        let ids = BuiltInActionCatalog.actions.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(BuiltInActionCatalog.sentenceTranslateActionID))
        for action in BuiltInActionCatalog.actions + [BuiltInActionCatalog.sentenceTranslateAction] {
            #expect(!action.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(BuiltInActionCatalog.isBuiltInAction(action))
        }

        let custom = ActionConfig(id: UUID().uuidString, name: "Custom", prompt: "Summarize", outputType: .markdown)
        #expect(!BuiltInActionCatalog.isBuiltInAction(custom))
    }

    @Test("WordLookupDetector detects short words/phrases without matching long prose")
    func wordLookupDetectorBoundaries() {
        #expect(WordLookupDetector.isWordOrPhrase("ephemeral"))
        #expect(WordLookupDetector.isWordOrPhrase("take off"))
        #expect(!WordLookupDetector.isWordOrPhrase(
            "This is a complete multi-clause sentence explaining an architectural trade-off in detail."
        ))
    }

    @Test("HMAC signature format uses <timestamp>:<internal-path> including nested model slashes")
    func cloudAuthHMACContract() {
        let timestamp = "1700000000"
        let path = "/qwen/qwen3.7-flash/chat/completions"
        let sig1 = CloudAuthHelper.generateSignature(timestamp: timestamp, path: path)
        let sig2 = CloudAuthHelper.generateSignature(timestamp: timestamp, path: path)
        let sigWithAPIPrefix = CloudAuthHelper.generateSignature(timestamp: timestamp, path: "/api\(path)")
        #expect(sig1 == sig2)
        #expect(sig1.count == 64)
        #expect(sig1 != sigWithAPIPrefix)
    }

    @Test("DesignMetrics follow 4pt spacing rhythm and canonical corner radii")
    func designMetricsInvariants() {
        let spacings = [
            TLingoSpacing.xxs,
            TLingoSpacing.xs,
            TLingoSpacing.sm,
            TLingoSpacing.md,
            TLingoSpacing.lg,
            TLingoSpacing.xl,
        ]
        #expect(spacings == [4, 8, 12, 16, 20, 24])
        #expect(spacings.allSatisfy { $0.truncatingRemainder(dividingBy: 4) == 0 })

        let radii = [
            TLingoRadius.small,
            TLingoRadius.medium,
            TLingoRadius.large,
            TLingoRadius.extraLarge,
        ]
        #expect(radii == [8, 12, 18, 24])
    }

    @Test("Microsoft translator language mapping handles Chinese scripts, Serbian, Kurdish, and unsupported codes")
    func microsoftTranslatorCodeMapping() {
        #expect(MicrosoftTranslateService.translatorCode(for: "zh") == "zh-Hans")
        #expect(MicrosoftTranslateService.translatorCode(for: "zh-CN") == "zh-Hans")
        #expect(MicrosoftTranslateService.translatorCode(for: "zh-SG") == "zh-Hans")
        #expect(MicrosoftTranslateService.translatorCode(for: "zh-TW") == "zh-Hant")
        #expect(MicrosoftTranslateService.translatorCode(for: "zh-HK") == "zh-Hant")
        #expect(MicrosoftTranslateService.translatorCode(for: "zh-MO") == "zh-Hant")
        #expect(MicrosoftTranslateService.translatorCode(for: "sr") == "sr-Cyrl")
        #expect(MicrosoftTranslateService.translatorCode(for: "ku") == "kmr")
        #expect(MicrosoftTranslateService.translatorCode(for: "nonexistent-lang") == nil)
    }

    @Test("Language equivalence separates Chinese scripts for translation while normalizing default scripts")
    func languageEquivalenceContracts() {
        #expect(!SourceLanguageDetector.languagesAreSame("zh-Hans", "zh-Hant"))
        #expect(SourceLanguageDetector.detectionLanguagesAreEquivalent("zh-Hans", "zh-Hant"))
        #expect(SourceLanguageDetector.languagesAreSame("en", "en-Latn"))
        #expect(SourceLanguageDetector.languagesAreSame("en-US", "en"))
    }
}

//
//  AppPreferencesPaywallOnboardingTests.swift
//  ShareCoreTests
//

import Foundation
import Testing

@testable import ShareCore

@MainActor
@Suite("Paywall onboarding preferences", .serialized)
struct AppPreferencesPaywallOnboardingTests {
    /// Runs `body` with preferences over a fresh defaults suite.
    private func withPreferences(_ body: (AppPreferences, UserDefaults) throws -> Void) throws {
        try withTemporaryDefaults("AppPreferencesPaywallOnboardingTests") { defaults in
            try body(AppPreferences(defaults: defaults), defaults)
        }
    }

    @Test("iOS paywall onboarding defaults to unseen, and its seen state persists and refreshes")
    func paywallOnboardingSeenState() throws {
        try withPreferences { preferences, defaults in
            #expect(!preferences.hasSeenIOSPaywallOnboarding)
            preferences.setHasSeenIOSPaywallOnboarding(true)
            #expect(AppPreferences(defaults: defaults).hasSeenIOSPaywallOnboarding)
        }
        try withPreferences { preferences, defaults in
            defaults.set(true, forKey: "has_seen_ios_paywall_onboarding")
            preferences.refreshFromDefaults()
            #expect(preferences.hasSeenIOSPaywallOnboarding)
        }
    }

    @Test("Default translation onboarding starts unseen and incomplete, and its seen state persists and refreshes")
    func defaultTranslationOnboardingSeenState() throws {
        try withPreferences { preferences, defaults in
            #expect(!preferences.hasSeenDefaultTranslationOnboarding)
            #expect(!preferences.hasCompletedDefaultTranslationTrial)
            #expect(preferences.lastDefaultTranslationTrialAt == nil)
            preferences.setHasSeenDefaultTranslationOnboarding(true)
            #expect(AppPreferences(defaults: defaults).hasSeenDefaultTranslationOnboarding)
        }
        try withPreferences { preferences, defaults in
            defaults.set(true, forKey: "ios_default_translation_onboarding_seen")
            preferences.refreshFromDefaults()
            #expect(preferences.hasSeenDefaultTranslationOnboarding)
        }
    }

    @Test("Default translation trial invocation persists completion and timestamp, and refresh picks them up")
    func defaultTranslationTrialInvocation() throws {
        try withPreferences { preferences, defaults in
            let date = Date(timeIntervalSince1970: 1_800_000_000)
            preferences.recordDefaultTranslationTrialInvocation(date: date)
            let reloaded = AppPreferences(defaults: defaults)
            #expect(reloaded.hasCompletedDefaultTranslationTrial)
            #expect(reloaded.lastDefaultTranslationTrialAt == date)
        }
        try withPreferences { preferences, defaults in
            let date = Date(timeIntervalSince1970: 1_800_000_100)
            defaults.set(true, forKey: "ios_default_translation_trial_completed")
            defaults.set(date, forKey: "ios_default_translation_trial_last_invoked_at")
            preferences.refreshFromDefaults()
            #expect(preferences.hasCompletedDefaultTranslationTrial)
            #expect(preferences.lastDefaultTranslationTrialAt == date)
        }
    }

    @Test("satisfaction prompt ignores old shown-only cooldown")
    func satisfactionPromptIgnoresOldShownOnlyCooldown() throws {
        try withTemporaryDefaults("AppPreferencesPaywallOnboardingTests") { defaults in
            defaults.set("3.4.27", forKey: "satisfaction_prompt_last_version")
            defaults.set(Date(), forKey: "satisfaction_prompt_last_date")
            #expect(AppPreferences(defaults: defaults).shouldShowSatisfactionPrompt)
        }
    }

    @Test("satisfaction prompt response starts seven day cooldown")
    func satisfactionPromptResponseStartsSevenDayCooldown() throws {
        try withPreferences { preferences, defaults in
            preferences.markSatisfactionPromptResponded()
            #expect(!preferences.shouldShowSatisfactionPrompt)
            defaults.set(Date().addingTimeInterval(-8 * 24 * 3600), forKey: "satisfaction_prompt_last_response_date")
            #expect(preferences.shouldShowSatisfactionPrompt)
        }
    }
}

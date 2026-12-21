//
//  OnboardingTrialService.swift
//  ShareCore
//
//  Registers this device for the Worker's per-device onboarding trial quota.
//  DeviceCheck proves the device is genuine and lets the Worker refuse a
//  second registration after the Keychain device ID is reset.
//

import DeviceCheck
import Foundation
import os

private let logger = os.Logger(category: "OnboardingTrial")

@MainActor
enum OnboardingTrialService {
    /// Registration is idempotent on the Worker, so it is only cached for the
    /// current launch; a server-side reset recovers on the next launch.
    private static var registeredDeviceID: String?

    /// Device ID to send as `X-Onboarding-Device`, registering it first if needed.
    static func deviceID(using session: URLSession) async throws -> String {
        guard let deviceID = DeviceIdentifierStore.current() else {
            throw LLMServiceError.trialUnavailable
        }
        if registeredDeviceID == deviceID { return deviceID }
        try await register(deviceID: deviceID, using: session)
        registeredDeviceID = deviceID
        return deviceID
    }

    private static func register(deviceID: String, using session: URLSession) async throws {
        guard DCDevice.current.isSupported else { throw LLMServiceError.trialUnavailable }
        let token: Data
        do {
            token = try await DCDevice.current.generateToken()
        } catch {
            logger.error("DeviceCheck token failed: \(error.logSummary, privacy: .public)")
            throw LLMServiceError.trialUnavailable
        }

        var request = URLRequest.cloudWorker("/onboarding/trial")
        request.httpBody = try JSONEncoder().encode([
            "deviceID": deviceID,
            "deviceToken": token.base64EncodedString(),
        ])
        do {
            _ = try await session.successfulData(for: request)
        } catch {
            logger.error("Trial registration failed: \(error.logSummary, privacy: .public)")
            throw error
        }
    }
}

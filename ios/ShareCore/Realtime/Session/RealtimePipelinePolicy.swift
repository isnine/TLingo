#if os(macOS)
    import Foundation

    extension RealtimePipelineCoordinator {
        nonisolated static func distinctRecognitionModelIDs(
            in configurations: [RealtimeLaneConfiguration]
        ) -> [String] {
            var seen = Set<String>()
            return configurations.compactMap { configuration in
                let modelID = configuration.recognitionModel.id
                return seen.insert(modelID).inserted ? modelID : nil
            }
        }

        nonisolated static func validated(
            _ configurations: [RealtimeLaneConfiguration],
            physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
        ) throws -> [RealtimeLaneConfiguration] {
            guard !configurations.isEmpty else {
                throw RealtimePipelineError.missingLane
            }
            guard configurations.count <= maximumLaneCount else {
                throw RealtimePipelineError.maximumLaneCount
            }
            var combinations = Set<String>()
            for configuration in configurations {
                guard combinations.insert(configuration.combinationKey).inserted else {
                    throw RealtimePipelineError.duplicateLane
                }
            }
            let fluidModelCount = Set(configurations.compactMap { configuration -> String? in
                guard !configuration.translationProvider.streamsSpeechTranslation else { return nil }
                let model = configuration.recognitionModel
                return model.runtime.isLocalStreamingRuntime ? model.id : nil
            }).count
            let maximumFluidModelCount: Int
            if physicalMemory < 24 * 1024 * 1024 * 1024 {
                maximumFluidModelCount = 1
            } else if physicalMemory < 32 * 1024 * 1024 * 1024 {
                maximumFluidModelCount = 2
            } else {
                maximumFluidModelCount = 3
            }
            guard fluidModelCount <= maximumFluidModelCount else {
                throw RealtimePipelineError.tooManyLocalRecognitionModels
            }
            return configurations
        }
    }

    extension RealtimePipelineCoordinator {
        /// Re-reads the system pressure level in case the return-to-normal event was missed.
        func refreshMemoryPressure() {
            guard let elevated = RealtimeMemoryStatus.isPressureElevated(), elevated != isUnderMemoryPressure else { return }
            isUnderMemoryPressure = elevated
            onMemoryPressureChanged?(elevated)
        }
    }

    public struct RealtimeMemoryStatus: Equatable, Sendable {
        public let availableBytes: UInt64
        public let totalBytes: UInt64

        /// Free, inactive and purgeable pages, which macOS can hand out without swapping.
        public static func current() -> RealtimeMemoryStatus? {
            var stats = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
            let result = withUnsafeMutablePointer(to: &stats) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count)
            return RealtimeMemoryStatus(
                availableBytes: pages * UInt64(getpagesize()),
                totalBytes: ProcessInfo.processInfo.physicalMemory
            )
        }

        static func isPressureElevated() -> Bool? {
            var level: Int32 = 0
            var size = MemoryLayout<Int32>.size
            guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
            return level > 1
        }
    }

    enum RealtimePipelineError: LocalizedError, Equatable {
        case missingLane
        case maximumLaneCount
        case duplicateLane
        case modelNotDownloaded(String)
        case unsupportedTranslationProvider
        case memoryPressure
        case tooManyLocalRecognitionModels

        var errorDescription: String? {
            switch self {
            case .missingLane:
                return String(localized: "Add at least one realtime lane.")
            case .maximumLaneCount:
                return String(localized: "Realtime supports up to three lanes.")
            case .duplicateLane:
                return String(localized: "This recognition and translation combination already exists.")
            case let .modelNotDownloaded(modelName):
                return String(localized: "\(modelName) must be downloaded before starting realtime translation.")
            case .unsupportedTranslationProvider:
                return String(localized: "This translation provider cannot consume recognized text.")
            case .memoryPressure:
                return String(localized: "Wait for memory pressure to decrease before adding another realtime lane.")
            case .tooManyLocalRecognitionModels:
                return String(localized: "Reduce the number of distinct local recognition models on this Mac.")
            }
        }
    }

    public enum RealtimeStartBlocker: LocalizedError, Equatable {
        case missingLane
        case missingLanguageSelection
        case memoryPressure
        case tooManyLocalRecognitionModels
        case maximumLaneCount
        case duplicateLane
        case unsupportedRecognitionModel(String)
        case unsupportedSourceLanguage(String, String)
        case importedAudioRequired(String)
        case starting
        case stopping

        init?(_ error: RealtimePipelineError) {
            switch error {
            case .missingLane:
                self = .missingLane
            case .maximumLaneCount:
                self = .maximumLaneCount
            case .duplicateLane:
                self = .duplicateLane
            case .memoryPressure:
                self = .memoryPressure
            case .tooManyLocalRecognitionModels:
                self = .tooManyLocalRecognitionModels
            case .modelNotDownloaded, .unsupportedTranslationProvider:
                return nil
            }
        }

        public var errorDescription: String? {
            switch self {
            case .missingLane:
                return String(localized: "Add a realtime view before starting.")
            case .missingLanguageSelection:
                return String(localized: "Choose source and target languages before starting.")
            case .memoryPressure:
                return String(
                    localized:
                    "Memory pressure is too high. Close memory-intensive apps, remove a view, or choose a lighter model."
                )
            case .tooManyLocalRecognitionModels:
                return String(
                    localized:
                    "This Mac cannot run this many different local models. Remove a view or reuse the same recognition model."
                )
            case .maximumLaneCount:
                return String(localized: "Realtime supports up to three views. Remove an extra view before starting.")
            case .duplicateLane:
                return String(
                    localized:
                    "Two views use the same recognition and translation models. Change a model or remove the duplicate view."
                )
            case let .unsupportedRecognitionModel(modelName):
                return String(localized: "\(modelName) is unavailable on this Mac. Choose another recognition model.")
            case let .unsupportedSourceLanguage(modelName, languageName):
                return RecognitionModelDescriptor.unsupportedSourceLanguageMessage(
                    modelTitle: modelName,
                    languageName: languageName
                )
            case let .importedAudioRequired(modelName):
                return String(localized: "\(modelName) requires imported audio. Import an audio file or choose another model.")
            case .starting:
                return String(localized: "Starting realtime translation")
            case .stopping:
                return String(localized: "Stopping realtime translation")
            }
        }
    }
#endif

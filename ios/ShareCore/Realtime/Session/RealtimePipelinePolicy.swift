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

    public enum RealtimeMemoryPressureLevel: Int, Comparable, Equatable, Sendable {
        case normal = 1
        case warning = 2
        case critical = 4

        public var isElevated: Bool {
            self >= .warning
        }

        public var isCritical: Bool {
            self >= .critical
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    extension RealtimePipelineCoordinator {
        func refreshMemoryPressure() {
            guard let level = RealtimeMemoryStatus.pressureLevel(), level != memoryPressureLevel else { return }
            memoryPressureLevel = level
            onMemoryPressureChanged?(level)
        }
    }

    public struct RealtimeMemoryStatus: Equatable, Sendable {
        public let availableBytes: UInt64
        public let totalBytes: UInt64

        /// Free (excluding speculative overlap), file-backed cache, and purgeable pages.
        public static func current() -> RealtimeMemoryStatus? {
            var stats = vm_statistics64()
            var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
            let result = withUnsafeMutablePointer(to: &stats) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            var pageSize: vm_size_t = 0
            guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return nil }
            let totalBytes = ProcessInfo.processInfo.physicalMemory
            return RealtimeMemoryStatus(
                availableBytes: availableBytes(from: stats, pageSize: UInt64(pageSize), totalBytes: totalBytes),
                totalBytes: totalBytes
            )
        }

        static func availableBytes(
            from stats: vm_statistics64,
            pageSize: UInt64,
            totalBytes: UInt64
        ) -> UInt64 {
            // `free_count` already includes `speculative_count`, which is also counted in `external_page_count`.
            let freePages = stats.free_count > stats.speculative_count
                ? UInt64(stats.free_count - stats.speculative_count)
                : 0
            let reclaimablePages = freePages + UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)
            let (bytes, overflow) = reclaimablePages.multipliedReportingOverflow(by: pageSize)
            return overflow ? totalBytes : min(bytes, totalBytes)
        }

        public static func pressureLevel() -> RealtimeMemoryPressureLevel? {
            var level: Int32 = 0
            var size = MemoryLayout<Int32>.size
            guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
            if level >= 4 {
                return .critical
            }
            if level >= 2 {
                return .warning
            }
            return .normal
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

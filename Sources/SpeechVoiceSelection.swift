import Foundation

enum WatchSpeechLanguage: String, CaseIterable, Identifiable {
    case mandarin = "zh-CN"
    case vietnamese = "vi-VN"

    var id: String { rawValue }
    var title: String { self == .mandarin ? "中文" : "越南语" }

    func matches(_ tag: String) -> Bool {
        let code = tag.lowercased().replacingOccurrences(of: "_", with: "-")
        switch self {
        case .vietnamese: return code == "vi" || code.hasPrefix("vi-")
        case .mandarin:
            return code == "cmn" || code.hasPrefix("cmn-") ||
                ((code == "zh" || code.hasPrefix("zh-")) &&
                 !code.split(separator: "-").contains(where: { $0 == "hk" || $0 == "mo" }))
        }
    }
}

enum WatchSpeechRate: String, CaseIterable, Identifiable {
    case relaxed, natural, standard
    var id: String { rawValue }
    var label: String {
        switch self {
        case .relaxed: return "舒缓"
        case .natural: return "自然"
        case .standard: return "系统默认"
        }
    }
    var multiplier: Float {
        switch self {
        case .relaxed: return 0.85
        case .natural: return 0.94
        case .standard: return 1
        }
    }
}

enum WatchSpeechPitch: String, CaseIterable, Identifiable {
    case lower, original, higher
    var id: String { rawValue }
    var label: String {
        switch self {
        case .lower: return "偏低"
        case .original: return "原声"
        case .higher: return "偏高"
        }
    }
    var multiplier: Float {
        switch self {
        case .lower: return 0.88
        case .original: return 1
        case .higher: return 1.12
        }
    }
}

enum WatchSpeechGain {
    static func amplify(_ sample: Float) -> Float {
        guard sample.isFinite else { return 0 }
        let scaled = abs(sample) * 1.5
        let excess = max(0, scaled - 0.78)
        let limited = min(scaled, 0.78) + 0.2 * (1 - 0.2 / (excess + 0.2))
        return sample < 0 ? -limited : limited
    }
}

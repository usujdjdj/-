import Foundation

enum TranscriptAlignment: String, Codable, CaseIterable, Identifiable {
    case leading, centered, justified
    var id: Self { self }

    var title: String {
        switch self {
        case .leading: return "左对齐"
        case .centered: return "居中"
        case .justified: return "两端对齐"
        }
    }
}

struct TranscriptTypography: Codable, Equatable {
    static let defaults = TranscriptTypography()
    var fontSize = 17.0
    var lineHeight = 1.6
    var paragraphSpacing = 8.0
    var alignment: TranscriptAlignment = .leading
    var margin = 16.0
    var tracking = 0.0

    var bounded: Self {
        var value = self
        value.fontSize = Self.clamp(fontSize, to: 14...32, fallback: 17)
        value.lineHeight = Self.clamp(lineHeight, to: 1.08...1.7, fallback: 1.6)
        value.paragraphSpacing = Self.clamp(paragraphSpacing, to: 0...32, fallback: 8)
        value.margin = Self.clamp(margin, to: 8...32, fallback: 16)
        value.tracking = Self.clamp(tracking, to: 0...3, fallback: 0)
        return value
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : fallback
    }
}

enum TranscriptPreset: String, Codable, CaseIterable, Identifiable {
    case commute, night
    var id: Self { self }

    var title: String {
        switch self {
        case .commute: return "通勤大字"
        case .night: return "夜间高对比"
        }
    }

    var typography: TranscriptTypography {
        switch self {
        case .commute: return TranscriptTypography(fontSize: 28, lineHeight: 1.14, paragraphSpacing: 8, margin: 12)
        case .night: return TranscriptTypography(fontSize: 32, lineHeight: 1.12, paragraphSpacing: 10, margin: 12)
        }
    }
}

enum AquaCaptionLayout {
    static func shouldStack(original: String, translated: String, fontSize: Double) -> Bool {
        [original, translated].contains { text in
            if text.contains(where: \.isNewline) { return true }
            // Han characters occupy roughly two Latin character cells.
            let units = text.reduce(0) { width, character in
                let han = character.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
                return width + (han ? 2 : 1)
            }
            return Double(units) * max(28, fontSize) > 28 * 30
        }
    }
}

struct TranscriptTemplate: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let typography: TranscriptTypography
    var preset: TranscriptPreset?
}

struct TranscriptTypographyBook: Codable, Equatable {
    static let key = "univoice.transcriptTypography.v1"
    private(set) var current = TranscriptTypography.defaults
    private(set) var templates = [TranscriptTemplate]()
    private(set) var selectedID: UUID?
    private(set) var selectedPreset: TranscriptPreset?

    var displayPreset: TranscriptPreset { selectedPreset ?? .commute }

    var displayTypography: TranscriptTypography {
        if selectedID == nil && selectedPreset == nil && current == .defaults { return TranscriptPreset.commute.typography }
        return current
    }

    enum NameIssue: Error, Equatable { case empty, tooLong, duplicate }

    mutating func edit(_ value: TranscriptTypography) {
        let next = value.bounded
        guard current != next else { return }
        current = next
        selectedID = nil
        selectedPreset = nil
    }

    @discardableResult
    mutating func saveTemplate(named rawName: String) throws -> UUID {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw NameIssue.empty }
        guard name.count <= 40 else { throw NameIssue.tooLong }
        guard !templates.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            throw NameIssue.duplicate
        }
        let item = TranscriptTemplate(id: UUID(), name: name, typography: displayTypography, preset: selectedPreset)
        templates.append(item)
        current = item.typography
        selectedID = item.id
        return item.id
    }

    mutating func select(_ id: UUID) {
        guard let item = templates.first(where: { $0.id == id }) else { return }
        current = item.typography.bounded
        selectedID = id
        selectedPreset = item.preset
    }

    mutating func select(_ preset: TranscriptPreset) {
        current = preset.typography
        selectedID = nil
        selectedPreset = preset
    }

    mutating func useDefault() {
        current = .defaults
        selectedID = nil
        selectedPreset = nil
    }

    mutating func remove(_ id: UUID) {
        templates.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    static func load(from store: UserDefaults) throws -> Self {
        guard let stored = store.object(forKey: key) else { return Self() }
        guard let data = stored as? Data else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected template data"))
        }
        var result = try JSONDecoder().decode(Self.self, from: data)
        result.current = result.current.bounded
        if let id = result.selectedID, !result.templates.contains(where: { $0.id == id }) {
            result.selectedID = nil
        }
        return result
    }

    func write(to store: UserDefaults) throws {
        store.set(try JSONEncoder().encode(self), forKey: Self.key)
    }
}

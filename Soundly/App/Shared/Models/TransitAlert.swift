import Foundation

struct TransitAlert: Codable, Hashable, Identifiable {
    let id: String
    let summary: LocalizedStringValue?
    let description: LocalizedStringValue?
    let reason: String?
    let severity: String?

    init(
        id: String,
        summary: LocalizedStringValue? = nil,
        description: LocalizedStringValue? = nil,
        reason: String? = nil,
        severity: String? = nil
    ) {
        self.id = id
        self.summary = summary
        self.description = description
        self.reason = reason
        self.severity = severity
    }

    var summaryText: String {
        summary?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Service Alert"
    }

    var descriptionText: String {
        description?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var isHolidayAlert: Bool {
        reason?.lowercased() == "holiday"
    }
}

struct LocalizedStringValue: Codable, Hashable {
    let lang: String
    let value: String
}

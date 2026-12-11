import Foundation

nonisolated struct TransitAlert: Codable, Hashable, Identifiable, Sendable {
    nonisolated struct ActiveWindow: Codable, Hashable, Sendable {
        let from: Int64?
        let to: Int64?

        nonisolated init(from: Int64? = nil, to: Int64? = nil) {
            self.from = from
            self.to = to
        }

        nonisolated private static func normalizedEpochSeconds(_ raw: Int64) -> TimeInterval {
            // OneBusAway typically uses epoch milliseconds, while raw GTFS-RT feeds sometimes pass seconds.
            if raw > 10_000_000_000 {
                return TimeInterval(raw) / 1_000.0
            }
            return TimeInterval(raw)
        }

        nonisolated func hasExpired(at now: Date) -> Bool {
            guard let to, to > 0 else { return false }
            return Self.normalizedEpochSeconds(to) < now.timeIntervalSince1970
        }
    }

    nonisolated struct AffectedEntity: Codable, Hashable, Sendable {
        let agencyID: String?
        let routeID: String?
        let stopID: String?
        let directionID: String?

        nonisolated init(
            agencyID: String? = nil,
            routeID: String? = nil,
            stopID: String? = nil,
            directionID: String? = nil
        ) {
            self.agencyID = agencyID
            self.routeID = routeID
            self.stopID = stopID
            self.directionID = directionID
        }

        enum CodingKeys: String, CodingKey {
            case agencyID = "agencyId"
            case routeID = "routeId"
            case stopID = "stopId"
            case directionID = "directionId"
        }
    }

    nonisolated struct Consequence: Codable, Hashable, Sendable {
        let condition: String?

        nonisolated init(condition: String? = nil) {
            self.condition = condition
        }
    }

    nonisolated enum Category: Int, Comparable, Hashable, Sendable {
        case severeDisruption = 0
        case serviceDisruption = 1
        case scheduleAdvisory = 2
        case facilityNotice = 3

        nonisolated static func < (lhs: Category, rhs: Category) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    nonisolated enum BodyBlock: Hashable, Sendable {
        case paragraph(String)
        case bullet(String)
    }

    let id: String
    let summary: LocalizedStringValue?
    let description: LocalizedStringValue?
    let reason: String?
    let severity: String?
    let url: LocalizedStringValue?
    let creationTime: Int64?
    let activeWindows: [ActiveWindow]?
    let allAffects: [AffectedEntity]?
    let consequences: [Consequence]?
    let affectedRouteShortNames: [String]?

    /// Display values (cleaned title/body, link, line pills, category, tag) parsed once at construction.
    /// The parsing pipeline runs dozens of regex passes, so recomputing it on every SwiftUI body
    /// evaluation (e.g. each frame while the service-alert dropdown animates or scrolls) caused visible lag.
    private var derived = DerivedContent()

    nonisolated init(
        id: String,
        summary: LocalizedStringValue? = nil,
        description: LocalizedStringValue? = nil,
        reason: String? = nil,
        severity: String? = nil,
        url: LocalizedStringValue? = nil,
        creationTime: Int64? = nil,
        activeWindows: [ActiveWindow]? = nil,
        allAffects: [AffectedEntity]? = nil,
        consequences: [Consequence]? = nil,
        affectedRouteShortNames: [String]? = nil
    ) {
        self.id = id
        self.summary = summary
        self.description = description
        self.reason = reason
        self.severity = severity
        self.url = url
        self.creationTime = creationTime
        self.activeWindows = activeWindows
        self.allAffects = allAffects
        self.consequences = consequences
        self.affectedRouteShortNames = affectedRouteShortNames
        self.derived = computeDerivedContent()
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case summary
        case description
        case reason
        case environmentReason
        case equipmentReason
        case personnelReason
        case miscellaneousReason
        case severity
        case url
        case creationTime
        case activeWindows
        case allAffects
        case affects
        case consequences
        case affectedRouteShortNames
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let stringID = try? container.decode(String.self, forKey: .id) {
            self.id = stringID
        } else if let intID = try? container.decode(Int64.self, forKey: .id) {
            self.id = String(intID)
        } else {
            self.id = UUID().uuidString
        }

        self.summary = try container.decodeIfPresent(LocalizedStringValue.self, forKey: .summary)
        self.description = try container.decodeIfPresent(LocalizedStringValue.self, forKey: .description)
        self.severity = try container.decodeIfPresent(String.self, forKey: .severity)
        self.url = try container.decodeIfPresent(LocalizedStringValue.self, forKey: .url)
        self.creationTime = try container.decodeIfPresent(Int64.self, forKey: .creationTime)
        self.activeWindows = try container.decodeIfPresent([ActiveWindow].self, forKey: .activeWindows)
        self.consequences = try container.decodeIfPresent([Consequence].self, forKey: .consequences)
        self.affectedRouteShortNames = try container.decodeIfPresent([String].self, forKey: .affectedRouteShortNames)

        let candidateReasons: [String?] = [
            try container.decodeIfPresent(String.self, forKey: .reason),
            try container.decodeIfPresent(String.self, forKey: .environmentReason),
            try container.decodeIfPresent(String.self, forKey: .equipmentReason),
            try container.decodeIfPresent(String.self, forKey: .personnelReason),
            try container.decodeIfPresent(String.self, forKey: .miscellaneousReason),
        ]
        self.reason = candidateReasons
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        if let decodedAllAffects = try container.decodeIfPresent([AffectedEntity].self, forKey: .allAffects) {
            self.allAffects = decodedAllAffects
        } else {
            self.allAffects = try container.decodeIfPresent([AffectedEntity].self, forKey: .affects)
        }

        self.derived = computeDerivedContent()
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(summary, forKey: .summary)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(reason, forKey: .reason)
        try container.encodeIfPresent(severity, forKey: .severity)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encodeIfPresent(creationTime, forKey: .creationTime)
        try container.encodeIfPresent(activeWindows, forKey: .activeWindows)
        try container.encodeIfPresent(allAffects, forKey: .allAffects)
        try container.encodeIfPresent(consequences, forKey: .consequences)
        try container.encodeIfPresent(affectedRouteShortNames, forKey: .affectedRouteShortNames)
    }

    nonisolated func withAffectedRouteShortNames(_ names: [String]) -> TransitAlert {
        TransitAlert(
            id: id,
            summary: summary,
            description: description,
            reason: reason,
            severity: severity,
            url: url,
            creationTime: creationTime,
            activeWindows: activeWindows,
            allAffects: allAffects,
            consequences: consequences,
            affectedRouteShortNames: names.isEmpty ? nil : names
        )
    }

    // MARK: - Active Window & Line Matching

    /// Returns false only when `activeWindows` are explicitly attached and every window has already ended.
    nonisolated func isActive(at now: Date = .now) -> Bool {
        guard let activeWindows, !activeWindows.isEmpty else {
            return true
        }
        let windowsWithEnd = activeWindows.filter { ($0.to ?? 0) > 0 }
        guard !windowsWithEnd.isEmpty else {
            return true
        }
        return windowsWithEnd.contains { !$0.hasExpired(at: now) }
    }

    /// Identifies which Link lines (`1 Line`, `2 Line`) this alert explicitly targets.
    /// Returns an empty array for station-wide or system-wide alerts that apply across lines.
    nonisolated var affectedLines: [TransitMethod] {
        derived.affectedLines
    }

    nonisolated private func computeAffectedLines() -> [TransitMethod] {
        var foundLine1 = false
        var foundLine2 = false

        if let names = affectedRouteShortNames {
            for raw in names {
                let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if normalized == "1" || normalized == "1 line" {
                    foundLine1 = true
                } else if normalized == "2" || normalized == "2 line" {
                    foundLine2 = true
                }
            }
        }

        if let affects = allAffects {
            for entity in affects {
                guard let routeID = entity.routeID?.uppercased() else { continue }
                if routeID.contains("100479") || routeID.hasSuffix("_1LINE") || routeID == "1LINE" {
                    foundLine1 = true
                } else if routeID.contains("2LINE") || routeID.contains("2-LINE") {
                    foundLine2 = true
                }
            }
        }

        if !foundLine1 && !foundLine2 {
            let combinedText = "\(rawCleanedSummary) \(rawCleanedDescription)".lowercased()
            if Self.containsWholePhrase("1 line", in: combinedText) {
                foundLine1 = true
            }
            if Self.containsWholePhrase("2 line", in: combinedText) {
                foundLine2 = true
            }
        }

        var lines: [TransitMethod] = []
        if foundLine1 { lines.append(.line1) }
        if foundLine2 { lines.append(.line2) }
        return lines
    }

    nonisolated func isRelevant(for method: TransitMethod) -> Bool {
        guard method != .allRail else { return true }
        let lines = affectedLines
        guard !lines.isEmpty else {
            // Station-wide / general Link alert applies to any selected line at this station.
            return true
        }
        return lines.contains(method)
    }

    // MARK: - Cleaned Title, Body, Links & Metadata

    nonisolated var summaryText: String {
        cleanTitle
    }

    nonisolated var descriptionText: String {
        cleanDescription ?? ""
    }

    nonisolated var cleanTitle: String {
        derived.title
    }

    nonisolated var cleanDescription: String? {
        derived.body
    }

    nonisolated var bodyBlocks: [BodyBlock] {
        derived.bodyBlocks
    }

    nonisolated private static func makeBodyBlocks(from body: String?) -> [BodyBlock] {
        guard let body, !body.isEmpty else {
            return []
        }

        var blocks: [BodyBlock] = []
        let paragraphs = body.components(separatedBy: "\n\n")
        for chunk in paragraphs {
            let lines = chunk
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            var paragraphAccumulator: [String] = []
            func flushParagraph() {
                guard !paragraphAccumulator.isEmpty else { return }
                blocks.append(.paragraph(paragraphAccumulator.joined(separator: " ")))
                paragraphAccumulator.removeAll()
            }

            for line in lines {
                if line.hasPrefix("• ") {
                    flushParagraph()
                    let item = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if !item.isEmpty {
                        blocks.append(.bullet(item))
                    }
                } else {
                    paragraphAccumulator.append(line)
                }
            }
            flushParagraph()
        }

        return blocks
    }

    nonisolated var resolvedURL: URL? {
        derived.url
    }

    nonisolated var linkLabelText: String {
        guard let host = resolvedURL?.host?.lowercased() else {
            return "More details"
        }
        if host.contains("soundtransit.org") {
            return "More info on Sound Transit"
        }
        return "More details"
    }

    nonisolated var hasAdditionalDetails: Bool {
        !derived.bodyBlocks.isEmpty || derived.url != nil
    }

    nonisolated var isHolidayAlert: Bool {
        derived.isHolidayAlert
    }

    nonisolated private static func resolveIsHolidayAlert(reason: String?, title: String) -> Bool {
        if reason?.lowercased() == "holiday" {
            return true
        }
        let lowerTitle = title.lowercased()
        return lowerTitle.contains("holiday schedule") || lowerTitle.contains("holiday service")
    }

    nonisolated var category: Category {
        derived.category
    }

    nonisolated private static func resolveCategory(
        isHolidayAlert: Bool,
        severity: String?,
        consequences: [Consequence]?,
        title: String,
        body: String?
    ) -> Category {
        if isHolidayAlert {
            return .scheduleAdvisory
        }

        let sev = (severity ?? "").lowercased()
        let conditions = (consequences ?? []).compactMap { $0.condition?.uppercased() }
        let lowerCombined = "\(title) \(body ?? "")".lowercased()

        // Facility / accessibility notices (elevators, escalators, parking, ORCA machines)
        let mentionsFacility =
            lowerCombined.contains("elevator") ||
            lowerCombined.contains("escalator") ||
            lowerCombined.contains("ticket machine") ||
            lowerCombined.contains("vending machine") ||
            lowerCombined.contains("parking garage") ||
            lowerCombined.contains("restroom")
        let mentionsTrainDisruption =
            lowerCombined.contains("delay") ||
            lowerCombined.contains("single-track") ||
            lowerCombined.contains("single track") ||
            lowerCombined.contains("shuttle bus") ||
            lowerCombined.contains("no train") ||
            lowerCombined.contains("suspended")

        if mentionsFacility && !mentionsTrainDisruption {
            return .facilityNotice
        }

        if sev.contains("severe") ||
             sev.contains("verysevere") ||
             conditions.contains("NO_SERVICE") ||
             lowerCombined.contains("service suspended") ||
             lowerCombined.contains("station closed") {
            return .severeDisruption
        }

        if conditions.contains("ADDITIONAL_SERVICE") ||
            lowerCombined.contains("extra service") ||
            lowerCombined.contains("special event") ||
            lowerCombined.contains("schedule change") {
            return .scheduleAdvisory
        }

        return .serviceDisruption
    }

    nonisolated var formattedReason: String? {
        Self.humanizeCode(reason)
    }

    nonisolated var formattedEffect: String? {
        guard let consequences else { return nil }
        for item in consequences {
            if let label = Self.humanizeCode(item.condition) {
                return label
            }
        }
        return nil
    }

    /// Concise human-readable tag for the alert's cause or effect (never raw codes like `Unknown_Cause`).
    nonisolated var metadataTagText: String? {
        derived.metadataTagText
    }

    nonisolated private func resolveMetadataTagText(category: Category, isHolidayAlert: Bool) -> String? {
        if let effect = formattedEffect {
            return effect
        }
        if let cause = formattedReason {
            return cause
        }
        switch category {
        case .facilityNotice:
            return "Station facility"
        case .scheduleAdvisory:
            return isHolidayAlert ? "Holiday schedule" : "Schedule notice"
        case .severeDisruption, .serviceDisruption:
            return nil
        }
    }

    // MARK: - Internal Parsing Pipeline

    private struct ParsedContent {
        let title: String
        let body: String?
        let url: URL?
    }

    /// Cached derived display values. Always compares equal / hashes to nothing because it is a pure
    /// function of the stored source fields, which already drive `TransitAlert`'s synthesized `Hashable`.
    nonisolated private struct DerivedContent: Hashable, @unchecked Sendable {
        var title: String = "Service Alert"
        var body: String? = nil
        var url: URL? = nil
        var bodyBlocks: [BodyBlock] = []
        var affectedLines: [TransitMethod] = []
        var isHolidayAlert: Bool = false
        var category: Category = .serviceDisruption
        var metadataTagText: String? = nil

        nonisolated static func == (lhs: DerivedContent, rhs: DerivedContent) -> Bool { true }
        nonisolated func hash(into hasher: inout Hasher) {}
    }

    /// Runs the full parsing pipeline exactly once per alert value.
    nonisolated private func computeDerivedContent() -> DerivedContent {
        let parsed = parsedContent
        let isHoliday = Self.resolveIsHolidayAlert(reason: reason, title: parsed.title)
        let resolvedCategory = Self.resolveCategory(
            isHolidayAlert: isHoliday,
            severity: severity,
            consequences: consequences,
            title: parsed.title,
            body: parsed.body
        )
        return DerivedContent(
            title: parsed.title,
            body: parsed.body,
            url: parsed.url,
            bodyBlocks: Self.makeBodyBlocks(from: parsed.body),
            affectedLines: computeAffectedLines(),
            isHolidayAlert: isHoliday,
            category: resolvedCategory,
            metadataTagText: resolveMetadataTagText(category: resolvedCategory, isHolidayAlert: isHoliday)
        )
    }

    nonisolated private var rawCleanedSummary: String {
        Self.sanitizeAlertMarkup(summary?.value ?? "")
    }

    nonisolated private var rawCleanedDescription: String {
        Self.sanitizeAlertMarkup(description?.value ?? "")
    }

    nonisolated private var parsedContent: ParsedContent {
        let rawSummary = summary?.value ?? ""
        let rawDescription = description?.value ?? ""

        let resolvedLink = Self.extractURL(
            explicitURLString: url?.value,
            rawSummary: rawSummary,
            rawDescription: rawDescription
        )

        var summaryClean = Self.sanitizeAlertMarkup(rawSummary)
            .replacingOccurrences(of: "\n", with: " ")
        summaryClean = Self.collapseHorizontalSpaces(summaryClean)
        summaryClean = Self.stripRedundantTitlePrefix(summaryClean)

        var descClean = Self.sanitizeAlertMarkup(rawDescription)
        if resolvedLink != nil {
            descClean = Self.stripTrailingURLBoilerplate(descClean)
        }

        var finalTitle = summaryClean
        var finalBody = descClean

        // If summary was omitted or generic, promote the first line or sentence of the description to the headline.
        if finalTitle.isEmpty || finalTitle.caseInsensitiveCompare("Service Alert") == .orderedSame {
            let promoted = Self.promoteHeadline(from: finalBody)
            if !promoted.headline.isEmpty {
                finalTitle = Self.stripRedundantTitlePrefix(promoted.headline)
                finalBody = promoted.remainingBody
            } else if finalTitle.isEmpty {
                finalTitle = "Service Alert"
            }
        }

        // Remove duplicated summary text when Sound Transit repeats the headline at the start of the description.
        finalBody = Self.stripDuplicatedLeadingHeadline(finalTitle, from: finalBody)

        if Self.normalizedComparisonText(finalBody) == Self.normalizedComparisonText(finalTitle) {
            finalBody = ""
        }

        let cleanedOptionalBody = finalBody.isEmpty ? nil : finalBody
        return ParsedContent(title: finalTitle, body: cleanedOptionalBody, url: resolvedLink)
    }

    // MARK: - Static Text Utilities

    nonisolated private static let ignoredCodes: Set<String> = [
        "",
        "UNKNOWN",
        "UNKNOWN_CAUSE",
        "OTHER_CAUSE",
        "UNKNOWN_EFFECT",
        "OTHER_EFFECT",
        "OTHER",
        "NONE",
        "DEFAULT",
        "UNDEFINED",
        "UNDEFINED_PROBLEM",
        "UNDEFINEDPROBLEM",
        "NO_EFFECT",
    ]

    nonisolated private static let knownCodeLabels: [String: String] = [
        "TECHNICAL_PROBLEM": "Equipment issue",
        "EQUIPMENT_FAILURE": "Equipment issue",
        "EQUIPMENTFAILURE": "Equipment issue",
        "SIGNAL_PROBLEM": "Signal issue",
        "SIGNALPROBLEM": "Signal issue",
        "SWITCH_PROBLEM": "Switch issue",
        "POWER_PROBLEM": "Power issue",
        "MAINTENANCE": "Maintenance",
        "MAINTENANCE_WORK": "Maintenance",
        "MAINTENANCEWORK": "Maintenance",
        "CONSTRUCTION": "Construction",
        "CONSTRUCTION_WORK": "Construction",
        "CONSTRUCTIONWORK": "Construction",
        "ACCIDENT": "Incident",
        "WEATHER": "Weather",
        "HEAVY_SNOW_FALL": "Snow / weather",
        "HEAVYSNOWFALL": "Snow / weather",
        "BAD_WEATHER": "Weather",
        "MEDICAL_EMERGENCY": "Medical emergency",
        "POLICE_ACTIVITY": "Police activity",
        "DEMONSTRATION": "Civic event",
        "STRIKE": "Labor action",
        "HOLIDAY": "Holiday schedule",
        "MODIFIED_SERVICE": "Modified service",
        "SIGNIFICANT_DELAYS": "Delays",
        "REDUCED_SERVICE": "Reduced service",
        "NO_SERVICE": "Service suspended",
        "DETOUR": "Reroute",
        "STOP_MOVED": "Stop moved",
        "STOP_CLOSED": "Station closed",
        "ADDITIONAL_SERVICE": "Extra service",
        "ACCESSIBILITY_ISSUE": "Accessibility",
    ]

    nonisolated static func humanizeCode(_ rawCode: String?) -> String? {
        guard let rawCode else { return nil }
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let upper = trimmed.uppercased()
        if ignoredCodes.contains(upper) {
            return nil
        }
        if let mapped = knownCodeLabels[upper] {
            return mapped
        }

        // Convert SNAKE_CASE, kebab-case, or camelCase into clean sentence-cased words.
        var spaced = ""
        let chars = Array(trimmed)
        for index in chars.indices {
            let ch = chars[index]
            if ch == "_" || ch == "-" {
                spaced.append(" ")
                continue
            }
            if index > 0 {
                let prev = chars[index - 1]
                if prev.isLowercase && ch.isUppercase {
                    spaced.append(" ")
                }
            }
            spaced.append(ch)
        }

        let words = spaced
            .split(whereSeparator: \.isWhitespace)
            .map { String($0).lowercased() }
        guard !words.isEmpty else { return nil }

        let joinedKey = words.joined(separator: "_").uppercased()
        if ignoredCodes.contains(joinedKey) {
            return nil
        }
        if let mapped = knownCodeLabels[joinedKey] {
            return mapped
        }

        var resultWords = words
        if let first = resultWords.first, let initial = first.first {
            resultWords[0] = String(initial).uppercased() + first.dropFirst()
        }
        return resultWords.joined(separator: " ")
    }

    nonisolated static func sanitizeAlertMarkup(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Convert structural HTML tags into line breaks and bullet points before removing remaining tags.
        text = replacingRegex(#"(?i)<br\s*/?>"#, in: text, with: "\n")
        text = replacingRegex(#"(?i)</(p|div|ul|ol|tr|h[1-6]|blockquote)>"#, in: text, with: "\n\n")
        text = replacingRegex(#"(?i)<li\b[^>]*>"#, in: text, with: "\n• ")
        text = replacingRegex(#"(?i)</li>"#, in: text, with: "\n")
        text = replacingRegex(#"<[^>]+>"#, in: text, with: "")

        text = decodeHTMLEntities(text)
        text = text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\t", with: " ")

        let rawLines = text.components(separatedBy: "\n")
        var cleanedLines: [String] = []
        cleanedLines.reserveCapacity(rawLines.count)

        for rawLine in rawLines {
            var line = collapseHorizontalSpaces(rawLine)
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("· ") {
                line = "• " + line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("•"), !line.hasPrefix("• ") {
                line = "• " + line.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            if line == "•" {
                continue
            }
            cleanedLines.append(line)
        }

        // Collapse multiple blank lines while keeping bullet lists tight and paragraphs cleanly separated.
        var outputLines: [String] = []
        var previousWasEmpty = true
        for line in cleanedLines {
            if line.isEmpty {
                if !previousWasEmpty {
                    outputLines.append("")
                    previousWasEmpty = true
                }
            } else {
                // Keep consecutive bullet items tight (single newline rather than double blank gap).
                if line.hasPrefix("• "),
                   outputLines.count >= 2,
                   outputLines.last == "",
                   outputLines[outputLines.count - 2].hasPrefix("• ") {
                    outputLines.removeLast()
                }
                outputLines.append(line)
                previousWasEmpty = false
            }
        }

        while outputLines.last == "" {
            outputLines.removeLast()
        }

        return outputLines.joined(separator: "\n")
    }

    nonisolated private static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }

        let namedEntities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&apos;", "'"),
            ("&#39;", "'"),
            ("&#039;", "'"),
            ("&rsquo;", "’"),
            ("&lsquo;", "‘"),
            ("&rdquo;", "”"),
            ("&ldquo;", "“"),
            ("&ndash;", "–"),
            ("&mdash;", "—"),
            ("&bull;", "•"),
            ("&middot;", "·"),
            ("&hellip;", "…"),
            ("&rarr;", "→"),
        ]

        var result = input
        for (entity, replacement) in namedEntities {
            if result.range(of: entity, options: .caseInsensitive) != nil {
                result = result.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
            }
        }

        // Decode numeric decimal (&#8211;) and hex (&#x2013;) HTML entities.
        if let regex = try? NSRegularExpression(pattern: #"&#(x?[0-9A-Fa-f]+);"#) {
            let nsString = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: nsString.length))
            for match in matches.reversed() where match.numberOfRanges >= 2 {
                let codeStr = nsString.substring(with: match.range(at: 1))
                let codePoint: UInt32?
                if codeStr.lowercased().hasPrefix("x") {
                    codePoint = UInt32(codeStr.dropFirst(), radix: 16)
                } else {
                    codePoint = UInt32(codeStr, radix: 10)
                }
                if let codePoint, let scalar = UnicodeScalar(codePoint) {
                    result = (result as NSString).replacingCharacters(in: match.range, with: String(scalar))
                }
            }
        }

        return result
    }

    nonisolated private static func extractURL(
        explicitURLString: String?,
        rawSummary: String,
        rawDescription: String
    ) -> URL? {
        if let explicitURLString, let url = validatedWebURL(from: explicitURLString) {
            return url
        }

        let combined = "\(rawDescription)\n\(rawSummary)"

        // Check <a href="..."> first before tags are stripped.
        if let hrefRegex = try? NSRegularExpression(pattern: #"(?i)href\s*=\s*["'](https?://[^"'\s>]+)["']"#) {
            let ns = combined as NSString
            if let match = hrefRegex.firstMatch(in: combined, range: NSRange(location: 0, length: ns.length)),
               match.numberOfRanges >= 2,
               let url = validatedWebURL(from: ns.substring(with: match.range(at: 1))) {
                return url
            }
        }

        if let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s<>"]+"#) {
            let ns = combined as NSString
            if let match = urlRegex.firstMatch(in: combined, range: NSRange(location: 0, length: ns.length)),
               let url = validatedWebURL(from: ns.substring(with: match.range)) {
                return url
            }
        }

        return nil
    }

    nonisolated private static func validatedWebURL(from raw: String) -> URL? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,);]>'\""))
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    nonisolated private static func stripTrailingURLBoilerplate(_ text: String) -> String {
        guard !text.isEmpty else { return text }

        // Remove standalone trailing "More info: https://..." or bare URL lines/clauses.
        var cleaned = replacingRegex(
            #"(?im)^\s*(?:for\s+more\s+information(?:\s*,?\s*visit)?|more\s+info(?:rmation)?|details|learn\s+more)\s*:?\s*https?://\S+\.?\s*$"#,
            in: text,
            with: ""
        )
        cleaned = replacingRegex(#"(?m)^\s*https?://\S+\s*$"#, in: cleaned, with: "")
        cleaned = replacingRegex(
            #"(?i)\s*(?:for\s+more\s+information(?:\s*,?\s*visit)?|more\s+info(?:rmation)?|details|learn\s+more)\s*:?\s*https?://\S+\.?\s*$"#,
            in: cleaned,
            with: ""
        )

        return sanitizeLineSpacing(cleaned)
    }

    nonisolated private static func stripRedundantTitlePrefix(_ title: String) -> String {
        let updated = replacingRegex(
            #"^(?i)(?:sound\s+transit\s+)?(?:service\s+alert|service\s+advisory|rider\s+alert|alert)\s*[:\-–—]\s*"#,
            in: title,
            with: ""
        )
        return updated.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func promoteHeadline(from body: String) -> (headline: String, remainingBody: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }

        let lines = trimmed.components(separatedBy: "\n")
        if let firstNonEmptyIdx = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let firstLine = lines[firstNonEmptyIdx]
                .replacingOccurrences(of: "^•\\s*", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let restLines = Array(lines.dropFirst(firstNonEmptyIdx + 1))
            let restJoined = sanitizeLineSpacing(restLines.joined(separator: "\n"))

            // If the first line is long single-paragraph prose with multiple sentences, split after the first sentence.
            if restJoined.isEmpty && firstLine.count > 120,
               let sentenceBreak = firstSentenceRange(in: firstLine) {
                let firstSentence = String(firstLine[..<sentenceBreak.upperBound]).trimmingCharacters(in: .whitespaces)
                let remainder = String(firstLine[sentenceBreak.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (firstSentence, remainder)
            }

            return (firstLine, restJoined)
        }

        return (trimmed, "")
    }

    nonisolated private static func firstSentenceRange(in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: #"^.{20,140}?[.!?](?=\s+[A-Z0-9])"#) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return Range(match.range, in: text)
    }

    nonisolated private static func stripDuplicatedLeadingHeadline(_ headline: String, from body: String) -> String {
        let trimmedHeadline = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHeadline.isEmpty, !trimmedBody.isEmpty else { return trimmedBody }

        let strippedPunctHeadline = trimmedHeadline.trimmingCharacters(in: CharacterSet(charactersIn: ".:;-–—!? "))
        guard strippedPunctHeadline.count >= 6 else { return trimmedBody }

        // Check case-insensitive prefix match on the raw body (with optional bullet or punctuation separator).
        let escaped = NSRegularExpression.escapedPattern(for: strippedPunctHeadline)
        let pattern = #"^(?i)(?:•\s*)?"# + escaped + #"(?:[.!?:;\-–—]+|\s)*(?:\n+|$|\s+)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = trimmedBody as NSString
            if let match = regex.firstMatch(in: trimmedBody, range: NSRange(location: 0, length: ns.length)),
               match.range.location == 0 {
                let remainder = ns.substring(from: match.range.length)
                return sanitizeLineSpacing(remainder)
            }
        }

        return trimmedBody
    }

    nonisolated private static func sanitizeLineSpacing(_ text: String) -> String {
        var result = replacingRegex(#"\n{3,}"#, in: text, with: "\n\n")
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    nonisolated private static func collapseHorizontalSpaces(_ line: String) -> String {
        line
            .split(omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
    }

    nonisolated private static func normalizedComparisonText(_ text: String) -> String {
        text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined()
    }

    nonisolated private static func containsWholePhrase(_ phrase: String, in lowercasedText: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
        guard let regex = try? NSRegularExpression(pattern: #"\b"# + escaped + #"\b"#) else {
            return lowercasedText.contains(phrase)
        }
        let ns = lowercasedText as NSString
        return regex.firstMatch(in: lowercasedText, range: NSRange(location: 0, length: ns.length)) != nil
    }

    nonisolated private static func replacingRegex(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}

nonisolated struct LocalizedStringValue: Codable, Hashable, Sendable {
    let lang: String?
    let value: String

    nonisolated init(lang: String? = "en", value: String) {
        self.lang = lang
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case lang
        case value
    }

    nonisolated init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let plainString = try? single.decode(String.self) {
            self.lang = nil
            self.value = plainString
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.lang = try container.decodeIfPresent(String.self, forKey: .lang)
        self.value = (try? container.decode(String.self, forKey: .value)) ?? ""
    }

    nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(lang ?? "en", forKey: .lang)
        try container.encode(value, forKey: .value)
    }
}

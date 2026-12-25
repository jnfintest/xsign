import Foundation

/// The license of something XSign includes, read from THIRD-PARTY-NOTICES.md
/// so the repository and the app show the same text.
public struct LicenseNotice: Hashable, Identifiable, Sendable {
    public var name: String
    public var paragraphs: [String]
    public var id: String { name }

    /// One notice for each "## " section with any text.
    public static func parse(_ markdown: String) -> [LicenseNotice] {
        var notices: [LicenseNotice] = []
        var name: String?
        var paragraphs: [String] = []
        var lines: [String] = []
        var inFence = false

        func endParagraph() {
            if !lines.isEmpty { paragraphs.append(unwrap(lines)) }
            lines = []
        }
        func endSection() {
            endParagraph()
            if let name, !paragraphs.isEmpty { notices.append(LicenseNotice(name: name, paragraphs: paragraphs)) }
            paragraphs = []
        }

        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("```") {
                inFence.toggle()
                endParagraph()
            } else if !inFence, line.hasPrefix("## ") {
                endSection()
                name = String(line.dropFirst(3))
            } else if line.isEmpty {
                endParagraph()
            } else {
                lines.append(line)
            }
        }
        endSection()
        return notices
    }

    /// License texts are broken at about 80 columns, which wraps badly on a
    /// phone. Joins a full line with the next one unless that starts a point.
    private static func unwrap(_ lines: [String]) -> String {
        var result = ""
        var previous = ""
        for line in lines {
            if !result.isEmpty {
                let startsPoint = line.range(of: #"^([*#-]|\(?[0-9a-zA-Z]{1,3}[.)]) "#, options: .regularExpression) != nil
                result += previous.count >= 50 && !startsPoint ? " " : "\n"
            }
            result += line
            previous = line
        }
        return result
    }
}

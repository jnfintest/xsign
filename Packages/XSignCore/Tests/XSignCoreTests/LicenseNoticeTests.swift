import XCTest
@testable import XSignCore

final class LicenseNoticeTests: XCTestCase {
    func testOneNoticePerSection() {
        let markdown = """
        # Third-party notices

        Intro that isn't a notice.

        ## First

        Used under the MIT license.

        ```
        MIT License

        Copyright (c) 2020 Someone

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software.
          * first point
          * second point
        ## not a heading
        ```

        ## Empty

        ## Second
        ```
        Text
        ```
        """
        let notices = LicenseNotice.parse(markdown)
        XCTAssertEqual(notices.map(\.name), ["First", "Second"])
        XCTAssertEqual(notices[0].paragraphs, [
            "Used under the MIT license.",
            "MIT License",
            "Copyright (c) 2020 Someone",
            // Lines broken to fit 80 columns are joined, so they wrap to the screen.
            "Permission is hereby granted, free of charge, to any person obtaining a copy of this software."
                + "\n* first point\n* second point\n## not a heading",
        ])
    }

    /// The file the app shows, and that has to travel with it.
    func testShippedNoticesCoverWhatXSignIncludes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let markdown = try String(contentsOf: root.appendingPathComponent("THIRD-PARTY-NOTICES.md"), encoding: .utf8)
        let notices = LicenseNotice.parse(markdown)
        let text = notices.map { "\($0.name)\n\($0.paragraphs.joined(separator: "\n"))" }.joined(separator: "\n")
        for expected in ["zsign", "OpenSSL", "Vapor", "ZIPFoundation", "swift-nio-ssl", "swift-certificates", "swift-crypto",
                         "BoringSSL", "llhttp", "zlib", "Apache License", "Niels Provos", "WIDE Project"] {
            XCTAssertTrue(text.contains(expected), "missing \(expected)")
        }
        XCTAssertEqual(Set(notices.map(\.name)).count, notices.count, "names must be unique")
        XCTAssertFalse(text.contains("```"))
    }
}

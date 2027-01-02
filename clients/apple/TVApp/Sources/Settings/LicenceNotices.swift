// SPDX-License-Identifier: MPL-2.0
// BUG-734: what this app is made of and under which licences. The notices are
// those of the Flutter app (lib/licenses.dart) that hold for Apple TV. The
// licence files of libmpv, FFmpeg and what is built into them come from
// Libmpv.framework, so they are of the build that plays here
// (MPVLGPL/scripts/make-xcframeworks.sh). Legal texts stay in English.
import Foundation

struct LicenceNotice: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    /// SPDX name, shown in the list; empty: see the text.
    var licence = ""
    var note = ""
    var files: [URL] = []
    /// The generated table of dependencies, for the crates of the core.
    var crateTable: URL?

    /// The whole text. Reads files: off the main actor.
    func text() -> String {
        var parts = note.isEmpty ? [] : [note]
        parts += files.compactMap(LicenceText.read)
        if let crateTable, let table = LicenceText.read(crateTable) {
            parts.append(LicenceText.crates(table).joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }
}

/// Everything the page Licences lists.
struct LicenceNotices: Sendable {
    /// Our LGPL libraries: separate frameworks inside the app.
    var libraries: [LicenceNotice]
    /// The rest: the app itself, its core, what is built into libmpv.
    var others: [LicenceNotice]

    func find(_ id: String) -> LicenceNotice? { (libraries + others).first { $0.id == id } }

    private static let ownBuild = "The app and its build scripts are open source: you can build it with your own version of this library."

    static func load(
        bundle: Bundle = .main,
        libmpv: URL? = Bundle.main.privateFrameworksURL?.appendingPathComponent("Libmpv.framework/licenses")
    ) -> LicenceNotices {
        func file(_ name: String, _ type: String = "txt") -> [URL] {
            bundle.url(forResource: name, withExtension: type).map { [$0] } ?? []
        }
        let lgpl = file("LGPL-2.1-or-later")
        var inside = components(in: libmpv)
        func library(_ id: String, _ name: String, does: String, source: String) -> LicenceNotice {
            // What the framework brought, else the text of the licence.
            let own = inside.removeValue(forKey: id) ?? []
            return LicenceNotice(
                id: id, title: name, licence: "LGPL-2.1-or-later",
                note: """
                \(name) \(does). It is a separate library inside the app, under the GNU Lesser General Public \
                License, version 2.1 or later. \(ownBuild)

                Source code: \(source)
                Build recipe: \(KinoluneSite.repository)/tree/main/tools/\(id)
                """,
                files: own.isEmpty ? lgpl : own
            )
        }
        let libraries = [
            library("mpv", "libmpv", does: "plays video and music", source: "https://github.com/mpv-player/mpv"),
            library("ffmpeg", "FFmpeg", does: "reads and decodes media files", source: "https://git.ffmpeg.org/ffmpeg.git"),
            library("libsmb2", "libsmb2", does: "opens SMB network folders", source: "https://github.com/sahlberg/libsmb2"),
        ]
        var others = [
            LicenceNotice(
                id: "kinolune", title: "Kinolune", licence: "MPL-2.0",
                note: """
                Kinolune is licensed under the Mozilla Public License, version 2.0.

                Source code: \(KinoluneSite.repository)
                """,
                files: file("MPL-2.0")
            ),
            LicenceNotice(
                id: "rust-crates", title: "Rust crates",
                note: """
                The core of Kinolune is written in Rust and is built with open-source crates, iroh and UniFFI \
                among them. This list covers the Kinolune apps on every platform; some crates are only in the \
                others. The source of each crate is on https://crates.io, and the licence files of all of them \
                are attached to every release: \(KinoluneSite.repository)
                """,
                crateTable: file("dependency-licences", "md").first
            ),
            LicenceNotice(
                id: "anime-offline-database", title: "anime-offline-database", licence: "ODbL-1.0",
                note: """
                Contains information from anime-offline-database (cedya77, continuation of manami-project), made \
                available under the Open Database License v1.0 (ODbL, https://opendatacommons.org/licenses/odbl/1-0/); \
                its contents under the Database Contents License v1.0 (https://opendatacommons.org/licenses/dbcl/1-0/). \
                Kinolune ships a derived database built from it (tools/anime-mappings/build.sh in \
                \(KinoluneSite.repository)), which is itself under the ODbL v1.0; the app updates it from the upstream \
                releases. Upstream: https://github.com/cedya77/anime-offline-database and \
                https://github.com/manami-project/anime-offline-database.

                Episode mappings from Anime-Lists (https://github.com/Anime-Lists/anime-lists) are downloaded by this \
                device from upstream; they are not part of the app.
                """,
                files: AnimeDatabase.licence(in: bundle).map { [$0] } ?? []
            ),
            LicenceNotice(id: "lucide", title: "Lucide", licence: "ISC, MIT", files: file("LICENSE-lucide")),
            LicenceNotice(
                id: "sintel", title: "Sintel", licence: "CC BY 3.0",
                note: """
                The film of the demo library: the Sintel trailer, (c) Blender Foundation, https://durian.blender.org. \
                Creative Commons Attribution 3.0. Re-encoded at a lower resolution.
                """,
                files: file("CC-BY-3.0")
            ),
        ]
        others += inside.keys.sorted { $0.lowercased() < $1.lowercased() }.map {
            LicenceNotice(id: "libmpv-" + $0, title: $0, note: "\($0) is built into libmpv or FFmpeg.", files: inside[$0] ?? [])
        }
        return LicenceNotices(libraries: libraries, others: others)
    }

    /// The licence files by component: «dav1d-COPYING» is of dav1d.
    static func components(in directory: URL?) -> [String: [URL]] {
        guard let directory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [:] }
        var found: [String: [URL]] = [:]
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = file.lastPathComponent
            // How the library was built, not a licence.
            if name.hasPrefix("BUILDINFO") || name.hasPrefix(".") { continue }
            let end = name.range(of: "-(LICEN[CS]E|COPYING|COPYRIGHT|FTL)", options: [.regularExpression, .caseInsensitive])
            let component = end.map { String(name[..<$0.lowerBound]) } ?? file.deletingPathExtension().lastPathComponent
            found[component, default: []].append(file)
        }
        return found
    }
}

/// Licence files as text for the screen.
enum LicenceText {
    static func read(_ file: URL) -> String? {
        guard let data = try? Data(contentsOf: file),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{0C}", with: "")
        return file.pathExtension == "html" ? withoutTags(plain) : plain
    }

    /// The notices of the Rust standard library come as a web page.
    static func withoutTags(_ html: String) -> String {
        var text = html
        for (pattern, with) in [
            ("(?is)<(style|script|head)\\b.*?</\\1>", ""), ("(?s)<[^>]+>", ""), ("[ \\t]+\\n", "\n"), ("\\n{3,}", "\n\n"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        for (entity, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: sign)
        }
        return text
    }

    /// The crates of the apps in docs/legal/dependency-licences.md, as
    /// «iroh 1.6.0: MIT OR Apache-2.0».
    static func crates(_ table: String) -> [String] {
        var found: [String] = []
        var inApps = false
        var inRows = false
        for line in table.split(separator: "\n") {
            if line.hasPrefix("## ") {
                inApps = line.hasPrefix("## Rust:") && line.contains("pa-ffi")
                inRows = false
            } else if inApps, line.hasPrefix("|---") {
                inRows = true
            } else if inApps, inRows, line.hasPrefix("|") {
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The bridge to Flutter is not in this app.
                guard cells.count == 3, !cells[0].hasPrefix("flutter_rust_bridge") else { continue }
                found.append("\(cells[0]) \(cells[1]): \(cells[2])")
            }
        }
        return found
    }

    /// Pieces that fit the screen: the remote scrolls by moving the focus
    /// from one to the next.
    static func blocks(_ text: String, lines most: Int = 14) -> [String] {
        var blocks: [String] = []
        var block: [Substring] = []
        func close() {
            let piece = block.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !piece.trimmingCharacters(in: .whitespaces).isEmpty { blocks.append(piece) }
            block = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            block.append(line)
            let blank = line.allSatisfy(\.isWhitespace)
            if block.count >= most || (blank && block.count > most / 2) { close() }
        }
        close()
        return blocks
    }
}

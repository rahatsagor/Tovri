import AppKit

struct VSCodeThemeFile {
    let url: URL
    let label: String
    let entry: String?
    private static let limit = 4 * 1024 * 1024

    private struct Package: Decodable {
        struct Contributions: Decodable {
            struct Variant: Decodable { let label: String?; let path: String }
            let themes: [Variant]
        }
        let contributes: Contributions
    }

    static func choices(at url: URL) throws -> [Self] {
        guard url.pathExtension.lowercased() == "vsix" else {
            return [Self(url: url, label: url.deletingPathExtension().lastPathComponent, entry: nil)]
        }
        let manifest = try member("extension/package.json", in: url)
        let variants = try JSONDecoder().decode(Package.self, from: manifest).contributes.themes
        let result = variants.prefix(256).compactMap { variant -> Self? in
            let path = variant.path.hasPrefix("./") ? String(variant.path.dropFirst(2)) : variant.path
            let ext = (path as NSString).pathExtension.lowercased()
            guard ["json", "jsonc"].contains(ext), path.utf8.count < 1024,
                  !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  path.rangeOfCharacter(from: CharacterSet(charactersIn: "*?[]\\").union(.controlCharacters)) == nil else { return nil }
            let fallback = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let label = variant.label.flatMap { $0.hasPrefix("%") ? nil : $0 } ?? fallback
            return Self(url: url, label: String(label.prefix(80)), entry: "extension/" + path)
        }
        guard !result.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    func definition() throws -> ThemeDefinition {
        let data = try entry.map { try Self.member($0, in: url) } ?? Document.readFile(url, maxBytes: Self.limit)
        return try ThemeDefinition.vsCode(data, fallbackName: label)
    }

    // Read just the manifest and chosen color file. Never install or unpack an extension.
    private static func member(_ path: String, in url: URL) throws -> Data {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = ["-p", url.path, path]
        task.environment = [:]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        defer {
            try? pipe.fileHandleForReading.close()
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
        }
        var data = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= limit else { throw CocoaError(.fileReadTooLarge) }
            data.append(chunk)
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}

extension ThemeDefinition {
    private struct VSCodeTheme: Decodable {
        struct Rule: Decodable {
            struct Style: Decodable { var foreground: String? }
            var scope: [String]
            var settings: Style
            enum CodingKeys: CodingKey { case scope, settings }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                settings = try c.decode(Style.self, forKey: .settings)
                if let one = try? c.decode(String.self, forKey: .scope) {
                    scope = [one]
                } else {
                    scope = try c.decodeIfPresent([String].self, forKey: .scope) ?? []
                }
            }
        }
        var name: String?
        var type: String?
        var colors: [String: String?]
        var tokenColors: [Rule]?
    }

    static func vsCode(_ data: Data, fallbackName: String) throws -> ThemeDefinition {
        let decoder = JSONDecoder()
        decoder.allowsJSON5 = true
        let source = try decoder.decode(VSCodeTheme.self, from: data)
        func color(_ key: String) -> String? {
            guard let value = source.colors[key] ?? nil else { return nil }
            if value.hasPrefix("#"), value.count == 5, value.dropFirst().allSatisfy(\.isHexDigit) {
                return "#" + value.dropFirst().map { "\($0)\($0)" }.joined()
            }
            guard isValidHex(value) else { return nil }
            return value
        }
        guard let bg = color("editor.background") else { throw CocoaError(.fileReadCorruptFile) }
        let rgb = NSColor(hex: bg)
        let dark = source.type.map { $0 == "dark" || $0 == "hc" }
            ?? (0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent < 0.5)
        var theme = ThemeDefinition(name: String(cleanName(source.name ?? fallbackName).prefix(maxNameLength)),
                                    dark: dark, background: bg,
                                    foreground: color("editor.foreground") ?? (dark ? "#EEEEEE" : "#222222"),
                                    accent: color("focusBorder") ?? color("button.background") ?? "#368AE6",
                                    selection: color("editor.selectionBackground"),
                                    lineHighlight: color("editor.lineHighlightBackground"),
                                    caret: color("editorCursor.foreground"), chrome: color("sideBar.background"))
        theme.ui.gutter = color("editorLineNumber.foreground")
        theme.ui.gutterActive = color("editorLineNumber.activeForeground")
        theme.ui.invisibles = color("editorWhitespace.foreground")
        theme.ui.guide = color("editorIndentGuide.background1") ?? color("editorIndentGuide.background")
        theme.ui.activeGuide = color("editorIndentGuide.activeBackground1") ?? color("editorIndentGuide.activeBackground")
        theme.ui.panel = color("panel.background")
        theme.ui.field = color("input.background")
        theme.ui.border = color("panel.border")
        theme.ui.tabActive = color("tab.activeBackground")
        theme.ui.sidebarSelection = color("list.activeSelectionBackground")
        theme.ui.findCurrent = color("editor.findMatchBackground")
        theme.ui.findMatch = color("editor.findMatchHighlightBackground")
        theme.ui.wordHighlight = color("editor.wordHighlightBackground")

        // Prefer a general rule over a language-specific one for the same token.
        let kinds: [String: TokenKind] = [
            "keyword": .keyword, "keyword.operator": .operatorSymbol, "storage": .storage,
            "string": .string, "string.regexp": .regex, "comment": .comment, "constant": .constant,
            "constant.numeric": .number, "constant.character.escape": .escape, "variable": .variable,
            "entity.name.function": .function, "support.function": .builtin, "entity.name.type": .type,
            "support.type": .type, "entity.name.tag": .tag, "entity.other.attribute-name": .attribute,
            "entity.name.class": .type, "variable.other.property": .property, "support.variable.property": .property,
            "markup.inserted": .inserted, "markup.deleted": .deleted, "markup.changed": .changed,
            "markup.underline.link": .link, "meta.preprocessor": .preprocessor, "storage.type": .type,
            "punctuation": .punctuation, "markup.heading": .heading, "markup.bold": .strong,
            "markup.italic": .emphasis, "markup.raw": .code, "invalid": .invalid
        ]
        var rank: [String: Int] = [:]
        for rule in source.tokenColors ?? [] {
            guard let value = rule.settings.foreground, isValidHex(value) else { continue }
            for list in rule.scope {
                for part in list.split(separator: ",") {
                    let scope = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard scope.utf8.count <= 150, !scope.contains(" ") else { continue }
                    var prefix = scope
                    while !prefix.isEmpty {
                        if let kind = kinds[prefix] {
                            let score = scope == prefix ? 2 : 1
                            if score >= rank[kind.key, default: 0] {
                                theme.tokens[kind.key] = value
                                rank[kind.key] = score
                            }
                            break
                        }
                        guard let dot = prefix.lastIndex(of: ".") else { break }
                        prefix.removeSubrange(dot...)
                    }
                }
            }
        }
        guard let valid = theme.validated() else { throw CocoaError(.fileReadCorruptFile) }
        return valid
    }
}

import Foundation

/// Turns a file path that a program printed as a link into the file it means.
///
/// Agents print links such as `docs/STATUS.md`, `/docs/STATUS.md` (from the
/// top of the repository) or `Sources/App.swift:12`. None of them is a URL, so
/// the terminal view alone cannot open them.
public enum TerminalLinks {
    /// The `file:` URL to open for `link`, or nil when the link must stay as it is
    /// (a real URL, or text that must not be turned into a path).
    ///
    /// A path is looked for in `directory`, then in each folder above it up to
    /// the top of the repository. When no file is found, a plain path still
    /// gives a URL, so that the user is told the file does not exist.
    public static func fileURL(for link: String, directory: String?, home: String = NSHomeDirectory(),
                               fileManager: FileManager = .default) -> URL? {
        guard !link.isEmpty, !link.hasPrefix("//"), !hasHiddenCharacters(link) else { return nil }
        if link.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:"#, options: .regularExpression) != nil {
            // "main.swift:12" reads as a URL with the scheme "main.swift". A name with a dot
            // before a line number is a file; "tel:112" and "localhost:8080" are not.
            guard link.range(of: #"^[^:]*[./][^:]*:[0-9]+(:[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        }

        // The path as written, then without a heading ("#now") and without a position (":12:4").
        var texts = [link]
        if let anchor = link.lastIndex(of: "#"), anchor != link.startIndex {
            texts.append(String(link[..<anchor]))
        }
        for text in texts {
            if let position = text.range(of: #":[0-9]+(:[0-9]+)?$"#, options: .regularExpression), position.lowerBound != text.startIndex {
                texts.append(String(text[..<position.lowerBound]))
            }
        }

        var missing: String?
        for text in texts {
            let places = places(for: text, directory: directory, home: home, fileManager: fileManager)
            if let found = places.first(where: { fileManager.fileExists(atPath: $0) }) {
                return URL(fileURLWithPath: found).standardizedFileURL
            }
            // The shortest text is the plain path: that is the file to name as missing.
            if let first = places.first { missing = first }
        }
        return missing.map { URL(fileURLWithPath: $0).standardizedFileURL }
    }

    /// Where the file of a path can be, most likely place first.
    private static func places(for text: String, directory: String?, home: String, fileManager: FileManager) -> [String] {
        if text == "~" { return [home] }
        if text.hasPrefix("~/") { return [home + String(text.dropFirst(1))] }
        let fromRoot = text.hasPrefix("/")
        var places = fromRoot ? [text] : []
        let relative = String(text.drop(while: { $0 == "/" }))
        guard let directory, directory.hasPrefix("/"), !relative.isEmpty else { return places }

        // The session's folder and, inside a repository, the folders above it up to the top.
        let start = URL(fileURLWithPath: directory).standardizedFileURL
        var folders = [start]
        var folder = start
        var inRepository = false
        for _ in 0..<64 {
            if fileManager.fileExists(atPath: folder.appendingPathComponent(".git").path) {
                inRepository = true
                break
            }
            if folder.path == "/" || folder.path == home { break }
            folder = folder.deletingLastPathComponent()
            folders.append(folder)
        }
        if !inRepository { folders = [start] }
        // A path that starts with "/" and is not a file on the disk counts from the top of the repository.
        if fromRoot { folders.reverse() }
        return places + folders.map { $0.appendingPathComponent(relative).path }
    }

    /// True when the session shows another computer, where a path does not name a file on this Mac.
    /// `shellDirectory` is what the shell reported with OSC 7, for example "file://server/home/me".
    public static func isRemote(shellDirectory: String?, foregroundProcess: String,
                                localHost: String = localHostName()) -> Bool {
        let program = (foregroundProcess as NSString).lastPathComponent.lowercased()
        if ["ssh", "mosh", "mosh-client", "telnet", "et", "sshpass", "autossh"].contains(program) { return true }
        guard let shellDirectory, let host = URL(string: shellDirectory)?.host?.lowercased(), !host.isEmpty else { return false }
        return !isThisMac(host, localHost: localHost)
    }

    /// Whether the computer named in a "file://" address is this one. No name means this one.
    public static func isThisMac(_ host: String, localHost: String = localHostName()) -> Bool {
        func short(_ name: String) -> String { String(name.lowercased().split(separator: ".").first ?? "") }
        return host.isEmpty || host.lowercased() == "localhost" || short(host) == short(localHost)
    }

    /// The name the shell also uses for this Mac. `ProcessInfo.hostName` can ask the network and give another name.
    public static func localHostName() -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        return gethostname(&buffer, buffer.count - 1) == 0 ? String(cString: buffer) : "localhost"
    }

    /// Line breaks, control characters and invisible characters. They can make a link show as another target.
    static func hasHiddenCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return true
            default: return false
            }
        }
    }
}

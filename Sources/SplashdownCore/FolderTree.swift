import Foundation

/// One heading in the sidebar when sessions are arranged by folder.
public struct FolderGroup: Equatable, Sendable {
    /// Absolute folder; nil collects sessions whose folder is not known.
    public var path: String?
    public var label: String
    public var depth: Int
    /// Sessions that are in exactly this folder, in their existing order.
    public var ids: [ID]
}

public enum FolderTree {
    final class Node {
        var name: String
        var children: [String: Node] = [:]
        var ids: [ID] = []
        init(name: String) { self.name = name }
    }

    /// Lays sessions out as the folder structure they work in.
    ///
    /// Folders that only lead to a single other folder are folded into it (`~/Projects/app`
    /// rather than three nested headings), so the list is as deep as the work really is.
    public static func build(_ items: [(id: ID, path: String?)], home: String = NSHomeDirectory()) -> [FolderGroup] {
        let root = Node(name: "")
        var unknown: [ID] = []
        for item in items {
            guard let raw = item.path, raw.hasPrefix("/") else {
                unknown.append(item.id)
                continue
            }
            var node = root
            for part in PathDisplay.normalized(raw).split(separator: "/").map(String.init) {
                if let next = node.children[part] {
                    node = next
                } else {
                    let next = Node(name: part)
                    node.children[part] = next
                    node = next
                }
            }
            node.ids.append(item.id)
        }
        var groups: [FolderGroup] = []
        func sorted(_ node: Node) -> [Node] {
            node.children.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        func visit(_ start: Node, parentPath: String, depth: Int, top: Bool) {
            // Walk down while the folder holds nothing but one subfolder.
            var node = start
            var path = parentPath + "/" + node.name
            var relative = node.name
            while node.ids.isEmpty, node.children.count == 1, let only = node.children.values.first {
                node = only
                path += "/" + node.name
                relative += "/" + node.name
            }
            groups.append(FolderGroup(path: path, label: top ? PathDisplay.short(path, home: home) : relative, depth: depth, ids: node.ids))
            for child in sorted(node) { visit(child, parentPath: path, depth: depth + 1, top: false) }
        }
        if !root.ids.isEmpty {
            groups.append(FolderGroup(path: "/", label: "/", depth: 0, ids: root.ids))
            for child in sorted(root) { visit(child, parentPath: "", depth: 1, top: false) }
        } else {
            for child in sorted(root) { visit(child, parentPath: "", depth: 0, top: true) }
        }
        if !unknown.isEmpty { groups.append(FolderGroup(path: nil, label: "No folder", depth: 0, ids: unknown)) }
        return groups
    }
}

/// Finds the picture a project uses for itself: an app icon, a logo or a favicon.
public enum ProjectIcon {
    static let folders = ["", ".splashdown", "assets", "Assets", "resources", "Resources", "public", "static", "images", "img", "docs",
                          ".github", "src/assets", "app", "src/app", "web", "site/assets", "build", "src-tauri/icons", ".idea"]
    static let names = ["icon.png", "icon.svg", "logo.png", "logo.svg", "app-icon.png", "AppIcon.png", "icon-1024.png", "icon-512.png",
                        "icon_512x512.png", "favicon.svg", "favicon.png", "apple-touch-icon.png", "logo192.png", "favicon.ico"]
    static let skipped: Set<String> = ["node_modules", ".git", ".build", "build", "dist", "Pods", "DerivedData", "vendor", "target", ".next", "venv", ".venv"]

    /// The project a folder belongs to: the nearest folder upwards that is a git repository, else the folder itself.
    public static func projectRoot(for directory: String, home: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        var dir = PathDisplay.normalized(directory)
        let home = PathDisplay.normalized(home)
        guard dir.hasPrefix("/"), dir != "/", dir != home else { return nil }
        let start = dir
        for _ in 0..<40 {
            if fm.fileExists(atPath: dir + "/.git") { return dir }
            let parent = (dir as NSString).deletingLastPathComponent
            if parent == dir || parent == "/" || parent == home || parent.isEmpty { break }
            dir = parent
        }
        return start
    }

    /// Path of the project's icon, or nil when it has none.
    public static func find(for directory: String, home: String = NSHomeDirectory()) -> String? {
        guard let root = projectRoot(for: directory, home: home) else { return nil }
        let fm = FileManager.default
        func usable(_ path: String) -> Bool {
            guard let attributes = try? fm.attributesOfItem(atPath: path), attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue else { return false }
            return size > 0 && size <= 8 * 1024 * 1024
        }
        for folder in folders {
            let base = folder.isEmpty ? root : root + "/" + folder
            for name in names where usable(base + "/" + name) { return base + "/" + name }
        }
        // An Xcode asset catalog: the largest picture of the app icon set.
        if let set = firstDirectory(named: "AppIcon.appiconset", under: root, depth: 4),
           let files = try? fm.contentsOfDirectory(atPath: set) {
            let pictures = files.filter { $0.lowercased().hasSuffix(".png") }.map { set + "/" + $0 }.filter(usable)
            let size: (String) -> Int = { ((try? fm.attributesOfItem(atPath: $0))?[.size] as? NSNumber)?.intValue ?? 0 }
            if let best = pictures.max(by: { size($0) < size($1) }) { return best }
        }
        for folder in ["", "Resources", "resources", "assets", "build"] {
            let base = folder.isEmpty ? root : root + "/" + folder
            if let files = try? fm.contentsOfDirectory(atPath: base),
               let icns = files.sorted().first(where: { $0.lowercased().hasSuffix(".icns") }), usable(base + "/" + icns) {
                return base + "/" + icns
            }
        }
        return nil
    }

    static func firstDirectory(named name: String, under root: String, depth: Int) -> String? {
        let fm = FileManager.default
        var queue = [(root, 0)]
        var visited = 0
        while !queue.isEmpty, visited < 400 {
            let (dir, level) = queue.removeFirst()
            visited += 1
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries.sorted() where !skipped.contains(entry) {
                let path = dir + "/" + entry
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                if entry == name { return path }
                if level + 1 < depth, !entry.hasPrefix(".") { queue.append((path, level + 1)) }
            }
        }
        return nil
    }
}

/// The main language of a project, for a stand-in icon when the project has no picture of its own.
public enum ProjectLanguage: String, CaseIterable, Sendable {
    case python, java, kotlin, swift, typescript, javascript, go, rust, csharp, cpp, c, ruby, php, dart, lua, shell

    /// Short text drawn on the stand-in icon.
    public var label: String {
        switch self {
        case .python: "Py"
        case .java: "Java"
        case .kotlin: "Kt"
        case .swift: "Sw"
        case .typescript: "TS"
        case .javascript: "JS"
        case .go: "Go"
        case .rust: "Rs"
        case .csharp: "C#"
        case .cpp: "C++"
        case .c: "C"
        case .ruby: "Rb"
        case .php: "PHP"
        case .dart: "Dt"
        case .lua: "Lua"
        case .shell: "sh"
        }
    }

    /// The colour the language is usually shown in, as 0xRRGGBB.
    public var color: UInt32 {
        switch self {
        case .python: 0x3572A5
        case .java: 0xB07219
        case .kotlin: 0x7F52FF
        case .swift: 0xF05138
        case .typescript: 0x3178C6
        case .javascript: 0xE8C518
        case .go: 0x00ADD8
        case .rust: 0xB7410E
        case .csharp: 0x178600
        case .cpp: 0xF34B7D
        case .c: 0x555555
        case .ruby: 0xCC342D
        case .php: 0x4F5D95
        case .dart: 0x00B4AB
        case .lua: 0x000080
        case .shell: 0x4EAA25
        }
    }

    static let extensions: [String: ProjectLanguage] = [
        "py": .python, "pyw": .python, "ipynb": .python,
        "java": .java, "kt": .kotlin, "kts": .kotlin, "swift": .swift,
        "ts": .typescript, "tsx": .typescript, "mts": .typescript,
        "js": .javascript, "jsx": .javascript, "mjs": .javascript, "cjs": .javascript,
        "go": .go, "rs": .rust, "cs": .csharp,
        "cpp": .cpp, "cc": .cpp, "cxx": .cpp, "hpp": .cpp, "hh": .cpp, "c": .c, "h": .c,
        "rb": .ruby, "php": .php, "dart": .dart, "lua": .lua, "sh": .shell, "zsh": .shell, "bash": .shell,
    ]

    /// Files at the top of a project that say what it is written in.
    static let markers: [String: ProjectLanguage] = [
        "pyproject.toml": .python, "requirements.txt": .python, "setup.py": .python, "Pipfile": .python, "uv.lock": .python,
        "pom.xml": .java, "build.gradle": .java, "settings.gradle": .java, "build.gradle.kts": .kotlin,
        "Package.swift": .swift, "tsconfig.json": .typescript, "package.json": .javascript,
        "go.mod": .go, "Cargo.toml": .rust, "CMakeLists.txt": .cpp, "Gemfile": .ruby, "composer.json": .php, "pubspec.yaml": .dart,
    ]

    /// The language most of the project's source is written in, or nil when there is no source to go by.
    public static func detect(for directory: String, home: String = NSHomeDirectory()) -> ProjectLanguage? {
        guard let root = ProjectIcon.projectRoot(for: directory, home: home) else { return nil }
        let fm = FileManager.default
        var score: [ProjectLanguage: Int] = [:]
        if let top = try? fm.contentsOfDirectory(atPath: root) {
            for entry in top {
                if let language = markers[entry] { score[language, default: 0] += 5 }
                if entry.hasSuffix(".csproj") || entry.hasSuffix(".sln") { score[.csharp, default: 0] += 5 }
            }
        }
        // A shallow look at the source files; header files count for C only when nothing else claims them.
        var queue = [(root, 0)]
        var seen = 0
        var headers = 0
        while !queue.isEmpty, seen < 3000 {
            let (dir, level) = queue.removeFirst()
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where !entry.hasPrefix(".") && !ProjectIcon.skipped.contains(entry) {
                seen += 1
                let path = dir + "/" + entry
                let ext = (entry as NSString).pathExtension.lowercased()
                if let language = extensions[ext] {
                    if ext == "h" { headers += 1 } else { score[language, default: 0] += 1 }
                } else if level < 4 {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { queue.append((path, level + 1)) }
                }
            }
        }
        if score.isEmpty, headers > 0 { return .c }
        // Shell scripts are glue in most projects: they win only when nothing else is there.
        let ranked = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
        return ranked.first(where: { $0.key != .shell })?.key ?? ranked.first?.key
    }
}

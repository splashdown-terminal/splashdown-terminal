import CryptoKit
import Foundation

/// A repository's own settings can name programs for git to run (a file-system monitor, filters, merge
/// drivers, a program to use on the remote…). Splashdown looks at repositories by itself, in whatever
/// folder a session is in, so it must not start such a program unless the user has said so.
///
/// Before git runs, the repository's local and worktree settings are read and compared with a list of
/// settings known to be harmless. Anything else, also a setting git gets in a later version, needs
/// the user's approval, which is kept per repository and for exactly those settings.
public struct GitSetting: Hashable, Codable, Sendable {
    /// Where the submodule is, for a setting of a submodule.
    public var submodule: String?
    public var key: String
    public var value: String

    public init(submodule: String? = nil, key: String, value: String) {
        self.submodule = submodule
        self.key = key
        self.value = value
    }

    /// "core.fsmonitor = ./watch", on one line, with line breaks and invisible characters shown. Never
    /// shortened: the user is asked about all of it, and the end of a command matters as much as its start.
    public var line: String {
        let place = submodule.map { "\($0): " } ?? ""
        return TextUtil.oneLine(TextUtil.showingHidden("\(place)\(key) = \(value)"), limit: .max)
    }

    /// What an approval of this setting is kept as; another value gives another one.
    var fingerprint: String {
        // Each part with its length, so two different settings never give the same bytes.
        let text = [submodule ?? "", key, value].map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The settings that need the user's approval, and the repository it is for.
public struct GitQuestion: Error, Equatable, Sendable, CustomStringConvertible {
    public var settings: [GitSetting]
    var place: String

    public var description: String { "the repository's settings start programs (\(names)), which you have not allowed" }

    /// "core.fsmonitor, filter.x.clean and 2 more"
    public var names: String {
        var seen = Set<String>()
        let keys = settings.map(\.key).filter { seen.insert($0).inserted }.map { TextUtil.sanitizeDisplay($0) }
        return keys.prefix(3).joined(separator: ", ") + (keys.count > 3 ? " and \(keys.count - 3) more" : "")
    }
}

public enum GitGuard {
    public enum Verdict: Equatable, Sendable {
        case clear
        case ask(GitQuestion)
        /// Not a repository git can read; nothing is run in it.
        case unreadable
    }

    /// For commands the app runs by itself: only the repository the app found is used, never a bare one
    /// lying in its files, and its hooks stay out of it. Not for the buttons: git hands these on to the
    /// hooks, which would then not work as they do in a terminal.
    static let unasked = ["-c", "safe.bareRepository=explicit", "-c", "core.hooksPath=/dev/null", "-c", "submodule.recurse=false"]

    /// Variables that would send git to another repository than the one that was checked.
    static let redirecting = ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
                              "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_CONFIG", "GIT_DISCOVERY_ACROSS_FILESYSTEM"]

    /// Whether git may run in the repository at `root` (the folder that holds `.git`).
    /// `submodules`: also those checked out in it, which git looks into when it stages or merges.
    public static func verdict(_ root: String, submodules: Bool = false) -> Verdict {
        guard let place = place(of: root) else { return .unreadable }
        var found: [GitSetting] = []
        guard collect(root, as: nil, submodules: submodules, depth: 0, into: &found) else { return .unreadable }
        guard !found.isEmpty else { return .clear }
        let question = GitQuestion(settings: found, place: place)
        return GitApprovals.shared.allows(question) ? .clear : .ask(question)
    }

    /// The verdict for one of the commands that only read, with the copy of the settings it is about. Without
    /// a copy (settings that include other files or are kept per worktree) git reads the repository's own.
    static func look(_ root: String) -> (verdict: Verdict, frozen: FrozenGit?) {
        guard let place = place(of: root), let checked = checked(root) else { return (.unreadable, nil) }
        let found = checked.settings + oldRemotes(root)
        guard !found.isEmpty else { return (.clear, checked.frozen) }
        let question = GitQuestion(settings: found, place: place)
        // Programs the user has allowed find the repository as they know it.
        return (GitApprovals.shared.allows(question) ? .clear : .ask(question), nil)
    }

    private static func collect(_ root: String, as name: String?, submodules: Bool, depth: Int, into found: inout [GitSetting]) -> Bool {
        guard let settings = questionable(root) else { return false }
        found += (settings + oldRemotes(root)).map { GitSetting(submodule: name, key: $0.key, value: $0.value) }
        guard submodules else { return true }
        guard let inside = submodulePaths(root) else { return false }
        for path in inside {
            guard depth < 8, collect(root + "/" + path, as: name.map { $0 + "/" + path } ?? path, submodules: true, depth: depth + 1, into: &found)
            else { return false }
        }
        return true
    }

    /// The submodules checked out in a repository; nil when they cannot be told.
    private static func submodulePaths(_ root: String) -> [String]? {
        // Commits of other repositories in the index: what git takes for a submodule, named in .gitmodules or not.
        let listed = Repos.run(unasked + ["-c", "core.fsmonitor=false", "ls-files", "--stage", "-z"], in: root, trimmed: false)
        guard listed.code == 0 else { return nil }
        return listed.out.split(separator: "\0").compactMap { entry in
            guard entry.hasPrefix("160000 "), let tab = entry.firstIndex(of: "\t") else { return nil }
            let path = String(entry[entry.index(after: tab)...])
            return FileManager.default.fileExists(atPath: root + "/" + path + "/.git") ? path : nil
        }
    }

    /// The same for a button, whose command may go into the submodules (`submodule.recurse`): their git folders can be
    /// among the files instead of in this one.
    static func writesStayInside(_ root: String, submodules: Bool, depth: Int = 0) -> Bool {
        guard writesStayInside(root) else { return false }
        guard submodules else { return true }
        guard depth < 8, let inside = submodulePaths(root) else { return false }
        return inside.allSatisfy { writesStayInside(root + "/" + $0, submodules: true, depth: depth + 1) }
    }

    /// Whether what git writes in its folder stays there. It writes through symbolic links, and what it
    /// writes holds text the repository chose (addresses, names). A link may therefore only lead to an ordinary
    /// file in the same git folder: one to a folder could lead on, through links in there, to anywhere.
    /// The hooks may be anywhere: git only reads those. Submodules and worktrees have git folders of their own inside.
    static func writesStayInside(_ root: String) -> Bool {
        guard let (gitDir, common) = Repos.gitDirs(of: root), let own = real(gitDir), let shared = real(common) else { return false }
        var left = 300_000

        enum Kind { case folder, other, bad }
        func kind(_ path: String, top: Bool) -> Kind {
            var info = stat()
            guard lstat(path, &info) == 0 else { return errno == ENOENT ? .other : .bad } // gone since the folder was read
            if info.st_mode & S_IFMT == S_IFDIR { return .folder }
            guard info.st_mode & S_IFMT == S_IFLNK else { return .other }
            guard let target = real(path) else {
                // The old way to say which branch is checked out, before its first commit.
                let named = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? ""
                return top && (path as NSString).lastPathComponent == "HEAD" && named.hasPrefix("refs/heads/") && !named.contains("..") ? .other : .bad
            }
            guard target.hasPrefix(own + "/") || target.hasPrefix(shared + "/"), stat(target, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .bad }
            return .other
        }
        func names(_ folder: String) -> [String]? {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
            left -= names.count
            return left > 0 ? names : nil
        }
        func files(_ folder: String, depth: Int) -> Bool {
            guard depth < 60, let names = names(folder) else { return false }
            return names.allSatisfy { name in
                switch kind(folder + "/" + name, top: false) {
                case .bad: return false
                case .other: return true
                case .folder: return files(folder + "/" + name, depth: depth + 1)
                }
            }
        }
        /// The many small folders of objects are only looked at themselves: git writes a new file there and then names it.
        func objects(_ folder: String) -> Bool {
            guard let names = names(folder) else { return false }
            return names.allSatisfy { name in
                let path = folder + "/" + name
                switch kind(path, top: false) {
                case .bad: return false
                case .other: return true
                case .folder: return name.count == 2 || files(path, depth: 0)
                }
            }
        }
        func modules(_ folder: String, depth: Int) -> Bool {
            guard depth < 60, let names = names(folder) else { return false }
            if names.contains("HEAD"), names.contains("objects") { return gitFolder(folder, depth: depth + 1) }
            return names.allSatisfy { name in
                switch kind(folder + "/" + name, top: false) {
                case .bad: return false
                case .other: return true
                case .folder: return modules(folder + "/" + name, depth: depth + 1)
                }
            }
        }
        func info(_ folder: String) -> Bool {
            guard kind(folder, top: false) == .folder, let names = names(folder) else { return false }
            return names.allSatisfy { name in
                if name == "exclude" || name == "attributes" { return true }
                switch kind(folder + "/" + name, top: false) {
                case .bad: return false
                case .other: return true
                case .folder: return files(folder + "/" + name, depth: 0)
                }
            }
        }
        func gitFolder(_ folder: String, depth: Int) -> Bool {
            guard depth < 60, let entries = names(folder) else { return false }
            return entries.allSatisfy { name in
                if name == "hooks" { return true }
                let path = folder + "/" + name
                // Lists git only reads, which people keep with their other settings.
                if name == "info" { return info(path) }
                switch kind(path, top: true) {
                case .bad: return false
                case .other: return true
                case .folder:
                    switch name {
                    case "objects": return objects(path)
                    case "modules": return modules(path, depth: depth + 1)
                    case "worktrees":
                        guard let trees = names(path) else { return false }
                        return trees.allSatisfy {
                            switch kind(path + "/" + $0, top: false) {
                            case .bad: return false
                            case .other: return true
                            case .folder: return gitFolder(path + "/" + $0, depth: depth + 1)
                            }
                        }
                    // Large files, many, and never written by git itself. Nothing leads in here: links to folders are refused.
                    case "lfs", "annex": return true
                    default: return files(path, depth: depth + 1)
                    }
                }
            }
        }
        return Set([own, shared]).allSatisfy { gitFolder($0, depth: 0) }
    }

    /// Remotes written the way git did before its settings file, a file each, that lead to a program.
    static func oldRemotes(_ root: String) -> [GitSetting] {
        guard let (_, common) = Repos.gitDirs(of: root) else { return [] }
        var found: [GitSetting] = []
        for folder in ["remotes", "branches"] {
            guard let names = Repos.names(under: common + "/" + folder, limit: 1000) else {
                found.append(GitSetting(key: folder, value: "more than can be looked through"))
                continue
            }
            for name in names.sorted() {
                let path = common + "/" + folder + "/" + name
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue { continue }
                let text = PlainFile.text(path)
                let addresses = (text ?? "").split(whereSeparator: \.isNewline).map { line -> String in
                    let line = line.trimmingCharacters(in: .whitespaces)
                    return (line.hasPrefix("URL:") ? String(line.dropFirst(4)) : line).trimmingCharacters(in: .whitespaces)
                }
                if text == nil || !addresses.allSatisfy(plainAddress) { found.append(GitSetting(key: folder + "/" + name, value: text ?? "")) }
            }
        }
        return found
    }

    // MARK: Reading the settings

    struct Known { var stamp: [Int64]; var settings: [GitSetting]; var frozen: FrozenGit? }
    private static let lock = NSLock()
    private nonisolated(unsafe) static var known: [String: Known] = [:]

    /// The settings of the repository at `root` that are not on the harmless list; nil when they cannot be read.
    static func questionable(_ root: String) -> [GitSetting]? { checked(root)?.settings }

    static func checked(_ root: String) -> Known? {
        guard let (gitDir, common) = Repos.gitDirs(of: root), let stamp = stamp(gitDir: gitDir, common: common) else { return nil }
        let key = [root, gitDir, common].joined(separator: "\0")
        if let hit = lock.withLock({ known[key] }), hit.stamp == stamp, hit.frozen?.isWhole != false { return hit }
        // Git must see the same repository as this function does, or the stamps say nothing.
        let dirs = Repos.run(unasked + ["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"], in: root)
        let lines = dirs.out.split(separator: "\n").map(String.init)
        guard dirs.code == 0, lines.count == 2, real(lines[0]) == real(gitDir), real(lines[1]) == real(common) else { return nil }
        func list(_ frozen: FrozenGit?) -> [(key: String, value: String?)]? {
            let listed = Repos.run(unasked + ["config", "--show-scope", "--includes", "--list", "-z"], in: root, trimmed: false, frozen: frozen)
            return listed.code == 0 ? parse(listed.out) : nil
        }
        // The copy is what is checked, whatever happens to the file it was made from.
        var frozen = FrozenGit(root: root, gitDir: gitDir, common: common)
        var read = frozen.flatMap { list($0) }
        if read == nil || read!.contains(where: { needsTheRepository($0.key, $0.value) }) {
            frozen?.remove(after: 0)
            frozen = nil
            read = list(nil)
        }
        guard let entries = read else { return nil }
        let settings = entries.filter { !harmless($0.key, $0.value, root: root) }.map { GitSetting(key: $0.key, value: $0.value ?? "") }
        // What an included file says can change without the repository's own files changing.
        let result = Known(stamp: stamp, settings: settings, frozen: frozen)
        if !entries.contains(where: { $0.key.hasPrefix("include.") || $0.key.hasPrefix("includeif.") }) {
            let old: [Known] = lock.withLock {
                var old: [Known] = []
                if known.count > 500 {
                    old = Array(known.values)
                    known.removeAll()
                }
                if let replaced = known.updateValue(result, forKey: key) { old.append(replaced) }
                return old
            }
            for one in old { one.frozen?.remove() }
        }
        return result
    }

    /// Settings that a copy of the file cannot stand in for: files named from where the settings are, settings
    /// of one worktree in a file of its own, and git's own file-system monitor, which outlives the command.
    private static func needsTheRepository(_ key: String, _ value: String?) -> Bool {
        key.hasPrefix("include.") || key.hasPrefix("includeif.") || key == "extensions.worktreeconfig"
            || (key == "core.fsmonitor" && !["false", "no", "off", "0", ""].contains((value ?? "true").lowercased()))
    }

    /// The local and worktree entries of `git config --show-scope --list -z`: scope NUL key LF value NUL.
    /// A key without "=" has no value. nil when the text does not have that form.
    static func parse(_ text: String) -> [(key: String, value: String?)]? {
        var parts = text.components(separatedBy: "\0")
        guard parts.popLast() == "", parts.count % 2 == 0 else { return nil }
        var entries: [(key: String, value: String?)] = []
        for index in stride(from: 0, to: parts.count, by: 2) where ["local", "worktree"].contains(parts[index]) {
            let entry = parts[index + 1]
            if let end = entry.firstIndex(of: "\n") {
                entries.append((String(entry[..<end]), String(entry[entry.index(after: end)...])))
            } else {
                entries.append((entry, nil))
            }
        }
        return entries
    }

    /// Changes when a file that holds settings does. The change time is the kernel's own: unlike the
    /// modification time, a program cannot set it back.
    private static func stamp(gitDir: String, common: String) -> [Int64]? {
        var stamp: [Int64] = []
        for file in [common + "/config", gitDir + "/config.worktree"] {
            for follow in [false, true] {
                var info = stat()
                if (follow ? stat(file, &info) : lstat(file, &info)) == 0 {
                    stamp += [Int64(info.st_dev), Int64(bitPattern: info.st_ino), Int64(info.st_size),
                              Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec)]
                } else if errno == ENOENT {
                    stamp.append(-1)
                } else {
                    return nil
                }
            }
        }
        return stamp
    }

    /// A path with every link followed; nil when there is nothing there.
    public static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What an approval is stored under. The worktrees of a repository share its settings and so its
    /// approval, but only those the repository itself knows of: any folder can claim to be a worktree,
    /// and a program named by a relative path would then be that folder's.
    static func place(of root: String) -> String? {
        guard let home = real(root), let (gitDir, common) = Repos.gitDirs(of: root) else { return nil }
        var info = stat()
        guard lstat(root + "/.git", &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFDIR { return home }
        guard info.st_mode & S_IFMT == S_IFREG, let own = real(gitDir), let shared = real(common), (shared as NSString).lastPathComponent == ".git",
              (own as NSString).deletingLastPathComponent == shared + "/worktrees",
              let back = PlainFile.text(own + "/gitdir") else { return home }
        let named = back.trimmingCharacters(in: .newlines)
        let pointer = named.hasPrefix("/") ? named : own + "/" + named
        guard (pointer as NSString).lastPathComponent == ".git", real((pointer as NSString).deletingLastPathComponent) == home else { return home }
        return (shared as NSString).deletingLastPathComponent
    }

    // MARK: The harmless list

    /// Whole keys (as git prints them: section and name in lower case).
    private static let plain: Set<String> = {
        let groups: [String: String] = [
            "core": """
            repositoryformatversion filemode bare logallrefupdates ignorecase precomposeunicode autocrlf eol safecrlf quotepath \
            compression loosecompression bigfilethreshold untrackedcache preloadindex sparsecheckout sparsecheckoutcone checkstat trustctime \
            hidedotfiles longpaths abbrev commentchar commentstring whitespace excludesfile attributesfile hookspath \
            fscache multipackindex commitgraph sharedrepository checkroundtripencoding warnambiguousrefs createobject fsync fsyncmethod \
            packedgitlimit packedgitwindowsize deltabasecachelimit maxtreedepth unsetenvvars restrictinheritedhandles
            """,
            "remote": "pushdefault", "branch": "autosetuprebase autosetupmerge sort",
            "user": "name email signingkey useconfigonly", "author": "name email", "committer": "name email",
            "commit": "gpgsign template verbose status cleanup", "tag": "gpgsign sort forcesignannotated", "gpg": "format mintrustlevel",
            "submodule": "active recurse fetchjobs propagatebranches alternatelocation alternateerrorstrategy",
            "lfs": """
            repositoryformatversion url pushurl fetchinclude fetchexclude fetchrecentalways fetchrecentrefsdays fetchrecentremoterefs \
            fetchrecentcommitsdays concurrenttransfers locksverify allowincompletepush basictransfersonly batch activitytimeout dialtimeout \
            tlstimeout keepalive skipdownloaderrors setlockablereadonly pruneoffsetdays pruneverifyremotealways pruneremotetocheck
            """,
            "merge": "conflictstyle ff log renamelimit renames directoryrenames stat verifysignatures autostash tool guitool branchdesc suppressdest renormalize",
            "diff": """
            algorithm renames renamelimit mnemonicprefix noprefix colormoved colormovedws context interhunkcontext indentheuristic ignoresubmodules \
            submodule statgraphwidth suppressblankempty wserrorhighlight orderfile relative dirstat autorefreshindex tool guitool wordregex
            """,
            "pull": "rebase ff", "push": "default autosetupremote followtags gpgsign useforceifincludes recursesubmodules",
            "fetch": "prune prunetags parallel writecommitgraph recursesubmodules output showforcedupdates fsckobjects unpacklimit negotiationalgorithm all",
            "rebase": "autosquash autostash updaterefs stat missingcommitscheck forkpoint rebasemerges abbreviatecommands",
            "gc": """
            auto autodetach autopacklimit pruneexpire worktreepruneexpire reflogexpire reflogexpireunreachable bigpackthreshold aggressivewindow \
            aggressivedepth writecommitgraph cruftpacks packrefs logexpiry maxcruftsize
            """,
            "maintenance": "auto strategy autodetach", "index": "version threads sparse skiphash recordendofindexentries recordoffsettable",
            "pack": "window depth threads windowmemory compression deltacachesize deltacachelimit packsizelimit usebitmaps usesparse writebitmaplookuptable indexversion allowpackreuse writereverseindex readreverseindex",
            "repack": "usedeltabaseoffset packkeptobjects usedeltaislands writebitmaps updateserverinfo",
            "feature": "manyfiles experimental", "splitindex": "maxpercentchange sharedindexexpire",
            "status": "showuntrackedfiles relativepaths short branch aheadbehind renames renamelimit showstash displaycommentprefix",
            "log": "date decorate follow abbrevcommit showroot excludedecoration mailmap initialdecorationset", "apply": "whitespace ignorewhitespace",
            "rerere": "enabled autoupdate", "init": "defaultbranch", "blame": "ignorerevsfile date coloring", "versionsort": "suffix",
            "transfer": "fsckobjects hiderefs unpacklimit", "http": "postbuffer version lowspeedlimit lowspeedtime", "protocol": "version",
            "credential": "username usehttppath", "receive": "denycurrentbranch denydeletes denynonfastforwards autogc fsckobjects unpacklimit",
            "extensions": "objectformat compatobjectformat worktreeconfig relativeworktrees partialclone preciousobjects noop submodulepathconfig",
            "gui": "wmstate geometry encoding", "hub": "protocol", "commitgraph": "generationversion maxnewfilters readchangedpaths",
            "checkout": "defaultremote guess workers thresholdforparallelism", "sparse": "expectfilesoutsideofpatterns", "worktree": "guessremote userelativepaths",
            "clone": "defaultremotename filtersubmodules", "stash": "showpatch showstat showincludeuntracked", "clean": "requireforce",
        ]
        var keys = Set<String>()
        for (section, names) in groups { for name in names.split(separator: " ") { keys.insert(section + "." + name) } }
        return keys
    }()

    /// Keys with a name in the middle ("remote.origin.url"): the section, then the last part.
    private static let named: [String: Set<String>] = [
        "remote": ["url", "pushurl", "fetch", "push", "tagopt", "prune", "prunetags", "mirror", "skipdefaultupdate", "skipfetchall",
                   "promisor", "partialclonefilter", "followremotehead", "gh-resolved", "github-desktop-pushurl"],
        "branch": ["remote", "pushremote", "merge", "rebase", "description", "base", "vscode-merge-base", "gh-merge-base", "gk-merge-base",
                   "gk-merge-target", "gk-merge-target-user", "gk-last-accessed", "gk-last-modified", "gk-associated-issues",
                   "github-pr-owner-number", "github-pr-base-branch", "gitbutler-base"],
        "submodule": ["url", "active", "branch", "ignore", "fetchrecursesubmodules", "shallow", "update"],
        "lfs": ["access", "locksverify"],
        "merge": ["name", "recursive"],
        "diff": ["xfuncname", "funcname", "binary", "wordregex", "cachetextconv", "algorithm"],
        "url": ["insteadof", "pushinsteadof"],
        "maintenance": ["enabled", "schedule", "auto"],
        "gitflow": ["master", "main", "develop", "feature", "bugfix", "release", "hotfix", "support", "versiontag", "hooks"],
    ]

    /// Sections whose settings only change colours and hints, or name commands for the user to type.
    private static let whole: Set<String> = ["advice", "color", "column", "alias"]

    /// The filter settings `git lfs install` writes, word for word.
    private static let lfsFilter: [String: Set<String>] = [
        "filter.lfs.clean": ["git-lfs clean -- %f"],
        "filter.lfs.smudge": ["git-lfs smudge -- %f", "git-lfs smudge --skip -- %f"],
        "filter.lfs.process": ["git-lfs filter-process", "git-lfs filter-process --skip"],
        "filter.lfs.required": ["true", "false"],
    ]

    private static let booleans: Set<String> = ["true", "false", "yes", "no", "on", "off", "1", "0", ""]

    /// True for a setting that cannot make git start a program of the repository's choosing, look at
    /// files elsewhere, or send what it signs in with somewhere else.
    static func harmless(_ key: String, _ value: String?, root: String) -> Bool {
        guard let dot = key.firstIndex(of: "."), let last = key.lastIndex(of: ".") else { return false }
        let section = String(key[..<dot]), name = String(key[key.index(after: last)...])
        let text = value ?? ""
        if key == "core.fsmonitor" { return booleans.contains(text.lowercased()) } // else the name of a program
        if key == "core.symlinks" { return booleans.contains(text.lowercased()) }
        if key == "core.worktree" { return leadsHome(text, root: root) }
        if key == "credential.helper" { return ["", "osxkeychain"].contains(text) }
        if let exact = lfsFilter[key] { return exact.contains(text) }
        // Without these a commit can hold a folder the disk takes for ".git".
        if key == "core.protecthfs" || key == "core.protectntfs" { 
            // Without "=" it is on; with nothing after the "=" it is off.
            return value == nil || ["true", "yes", "on", "1"].contains(text.lowercased())
        }
        // Newer versions of git take an address there: the branches would be kept somewhere else.
        if key == "extensions.refstorage" { return ["files", "reftable"].contains(text.lowercased()) }
        if dot == last {
            if key == "remote.pushdefault" { return plainAddress(text) }
            return whole.contains(section) || plain.contains(key)
        }
        let middle = String(key[key.index(after: dot)..<last])
        // Named on the command line, it would be read as an option.
        if ["remote", "branch"].contains(section), middle.hasPrefix("-") { return false }
        switch (section, name) {
        case ("remote", "url"), ("remote", "pushurl"), ("branch", "remote"), ("branch", "pushremote"), ("submodule", "url"):
            return plainAddress(text)
        case ("url", "insteadof"), ("url", "pushinsteadof"):
            // Put before the rest of an address, so it has to settle by itself how git gets there.
            return plainAddress(middle) && (middle.contains("://") || middle.contains("@") || middle.hasPrefix("/"))
        case ("submodule", "update"):
            return ["checkout", "rebase", "merge", "none"].contains(text)
        default:
            return whole.contains(section) || named[section]?.contains(name) == true
        }
    }

    /// Not "helper::address" or "helper://address", with which git starts the program git-remote-helper.
    static func plainAddress(_ text: String) -> Bool {
        if text.range(of: "^[^/:]*::", options: .regularExpression) != nil { return false }
        guard let scheme = text.range(of: "://") else { return true }
        return ["https", "http", "ssh", "git", "file", "git+ssh", "ssh+git"].contains(text[..<scheme.lowerBound].lowercased())
    }

    /// A submodule's settings name the folder its files are in, which is the one it was found in.
    private static func leadsHome(_ path: String, root: String) -> Bool {
        guard let (gitDir, _) = Repos.gitDirs(of: root), let home = real(root) else { return false }
        return real(path.hasPrefix("/") ? path : gitDir + "/" + path) == home
    }
}

/// What the user has allowed: per repository, the fingerprints of the settings that were shown.
/// Shared by the app and the service through a file in the Splashdown folder.
public final class GitApprovals: @unchecked Sendable {
    public static let shared = GitApprovals()

    private let lock = NSLock()
    private var file: URL?
    private var allowed: [String: [String]] = [:]
    private var stamp: Date?

    public init(file: URL? = nil) { self.file = file }

    /// Where approvals are kept; until this is set they last as long as the program.
    public func keep(in file: URL) {
        lock.withLock {
            self.file = file
            stamp = nil
            read()
        }
    }

    public func allows(_ question: GitQuestion) -> Bool {
        lock.withLock {
            read()
            let known = Set(allowed[question.place] ?? [])
            return question.settings.allSatisfy { known.contains($0.fingerprint) }
        }
    }

    /// Allows exactly the settings in the question, next to what was allowed before (another worktree may
    /// have settings of its own). When they have changed since it was shown, the next look asks again.
    public func allow(_ question: GitQuestion) {
        lock.withLock {
            read()
            let new = question.settings.map(\.fingerprint)
            allowed[question.place] = Array(((allowed[question.place] ?? []).filter { !new.contains($0) } + new).suffix(max(200, new.count)))
            guard let file else { return }
            try? JSONStore.save(allowed, to: file)
            stamp = modified(file)
        }
    }

    /// Takes up what the other program wrote.
    private func read() {
        guard let file else { return }
        let now = modified(file)
        guard now != stamp || now == nil else { return }
        stamp = now
        allowed = now == nil ? [:] : JSONStore.load([String: [String]].self, from: file) ?? [:]
    }

    private func modified(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }
}

import Foundation

public enum ShellQuote {
    /// Quotes a value so that POSIX shells read it back as one literal word.
    public static func quote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:=@%+,")
        // A leading = is zsh's command-path expansion, and so is one after a : in an assignment.
        if !value.hasPrefix("="), !value.contains(":="), value.unicodeScalars.allSatisfy({ safe.contains($0) }) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Quotes a value for fish, which does not understand the `'\''` idiom.
    public static func fishQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }

    /// Quotes a value for the shell at `path`; nil when it is a shell whose rules are not known here and the
    /// value holds a character they differ on.
    public static func quote(_ value: String, forShell path: String) -> String? {
        switch (path as NSString).lastPathComponent {
        case "zsh", "bash", "sh", "dash", "ksh", "mksh", "ash", "yash": return quote(value)
        case "fish": return fishQuote(value)
        // Their history expansion works inside quotes too.
        case "tcsh", "csh": return quote(value).replacingOccurrences(of: "!", with: "\\!")
        case "elvish": return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        // It takes the typographic quotes for plain ones.
        case "pwsh": return "'" + value.map { "'‘’‚‛".contains($0) ? "\($0)\($0)" : String($0) }.joined() + "'"
        default: return value.contains { "'\\!‘’‚‛".contains($0) } ? nil : quote(value)
        }
    }
}

public enum ShellKind: String, Sendable {
    case zsh, bash, fish, other

    public init(path: String) {
        switch (path as NSString).lastPathComponent {
        case "zsh": self = .zsh
        case "bash": self = .bash
        case "fish": self = .fish
        default: self = .other
        }
    }
}

public enum NameValidation {
    public static func aliasProblem(_ name: String) -> String? {
        if name.isEmpty { return "Name is empty" }
        if name.contains(where: { $0.isWhitespace }) { return "Name cannot contain spaces" }
        let bad = CharacterSet(charactersIn: "='\"`$&|;<>()\\/")
        if name.unicodeScalars.contains(where: { bad.contains($0) }) { return "Name contains a character the shell does not allow" }
        return nil
    }

    public static func envProblem(_ name: String) -> String? {
        if name.isEmpty { return "Name is empty" }
        let first = name.unicodeScalars.first!
        let letters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_")
        let rest = letters.union(CharacterSet(charactersIn: "0123456789"))
        if !letters.contains(first) { return "Name must start with a letter or underscore" }
        if !name.unicodeScalars.allSatisfy({ rest.contains($0) }) { return "Use only letters, digits and underscore" }
        return nil
    }

    /// Names that appear more than once among enabled entries of the same scope.
    public static func duplicates<T>(_ items: [T], name: (T) -> String, scope: (T) -> ID?, enabled: (T) -> Bool) -> Set<String> {
        var seen = Set<String>(), dupes = Set<String>()
        for item in items where enabled(item) && !name(item).isEmpty {
            let key = (scope(item) ?? "*") + "\u{0}" + name(item)
            if !seen.insert(key).inserted { dupes.insert(name(item)) }
        }
        return dupes
    }
}

public enum AliasEnvFile {
    /// Entries that apply to a context: global ones first, context ones after so they win.
    public static func effectiveAliases(_ all: [AliasEntry], contextID: ID?) -> [AliasEntry] {
        let usable = all.filter { $0.enabled && NameValidation.aliasProblem($0.name) == nil && !$0.value.isEmpty }
        return usable.filter { $0.contextID == nil } + usable.filter { $0.contextID != nil && $0.contextID == contextID }
    }

    public static func effectiveEnv(_ all: [EnvEntry], contextID: ID?) -> [EnvEntry] {
        let usable = all.filter { $0.enabled && NameValidation.envProblem($0.name) == nil }
        return usable.filter { $0.contextID == nil } + usable.filter { $0.contextID != nil && $0.contextID == contextID }
    }

    public static func envDictionary(_ all: [EnvEntry], contextID: ID?) -> [String: String] {
        var result: [String: String] = [:]
        for entry in effectiveEnv(all, contextID: contextID) { result[entry.name] = entry.value }
        return result
    }

    /// Secrets that apply to a context and have a value: global ones first, context ones after so they win.
    public static func effectiveSecrets(_ all: [SecretEntry], contextID: ID?) -> [SecretEntry] {
        let usable = all.filter { $0.enabled && $0.hasValue && NameValidation.envProblem($0.name) == nil }
        return usable.filter { $0.contextID == nil } + usable.filter { $0.contextID != nil && $0.contextID == contextID }
    }

    /// Script sourced by zsh and bash at start and whenever it changes.
    ///
    /// Secret values are never written here. When a context has secrets the script asks the
    /// background service for them, so the values only ever exist in the Keychain and in memory.
    public static func posixScript(aliases: [AliasEntry], env: [EnvEntry], secrets: [SecretEntry] = [], contextID: ID?) -> String {
        var lines = ["# Generated by Splashdown. Edit in Splashdown > Aliases & Environment."]
        for entry in effectiveEnv(env, contextID: contextID) {
            lines.append("export \(entry.name)=\(ShellQuote.quote(entry.value))")
        }
        if !effectiveSecrets(secrets, contextID: contextID).isEmpty {
            lines.append(#"if [ -n "$SPLASHDOWN_CTL" ]; then eval "$("$SPLASHDOWN_CTL" secrets-env 2>/dev/null)"; fi"#)
        }
        for entry in effectiveAliases(aliases, contextID: contextID) {
            lines.append("alias -- \(entry.name)=\(ShellQuote.quote(entry.value))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func fishScript(aliases: [AliasEntry], env: [EnvEntry], secrets: [SecretEntry] = [], contextID: ID?) -> String {
        var lines = ["# Generated by Splashdown. Edit in Splashdown > Aliases & Environment."]
        for entry in effectiveEnv(env, contextID: contextID) {
            lines.append("set -gx \(entry.name) \(ShellQuote.fishQuote(entry.value))")
        }
        if !effectiveSecrets(secrets, contextID: contextID).isEmpty {
            lines.append(#"if test -n "$SPLASHDOWN_CTL"; "$SPLASHDOWN_CTL" secrets-env --fish 2>/dev/null | source; end"#)
        }
        for entry in effectiveAliases(aliases, contextID: contextID) {
            lines.append("alias \(entry.name) \(ShellQuote.fishQuote(entry.value))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: System-wide

    /// The entries marked system-wide that are switched on and usable.
    public static func systemAliases(_ all: [AliasEntry]) -> [AliasEntry] { effectiveAliases(all, contextID: nil).filter(\.system) }
    public static func systemEnv(_ all: [EnvEntry]) -> [EnvEntry] { effectiveEnv(all, contextID: nil).filter(\.system) }

    /// Lines a shell evaluates to take on secret values (printed by `splashdownctl secrets-env`, never stored).
    public static func secretExports(_ values: [String: String], fish: Bool = false) -> String {
        values.keys.sorted().filter { NameValidation.envProblem($0) == nil }.map { name in
            fish ? "set -gx \(name) \(ShellQuote.fishQuote(values[name]!))" : "export \(name)=\(ShellQuote.quote(values[name]!))"
        }.joined(separator: "\n")
    }

    /// Reads `alias name='value'` lines, as printed by `alias` or written in an rc file.
    public static func parseAliases(_ text: String) -> [AliasEntry] {
        var result: [AliasEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("alias ") { line = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("-- ") { line = String(line.dropFirst(3)) }
            if line.hasPrefix("-g ") || line.hasPrefix("-s ") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<eq])
            let value = unquote(String(line[line.index(after: eq)...]))
            guard NameValidation.aliasProblem(name) == nil, !value.isEmpty else { continue }
            result.append(AliasEntry(name: name, value: value))
        }
        return result
    }

    /// Reads `export NAME=value` or `NAME=value` lines (dotenv style).
    public static func parseEnv(_ text: String) -> [EnvEntry] {
        var result: [EnvEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = unquote(String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
            guard NameValidation.envProblem(name) == nil else { continue }
            result.append(EnvEntry(name: name, value: value, secret: looksSecret(name)))
        }
        return result
    }

    public static func looksSecret(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["SECRET", "TOKEN", "PASSWORD", "PASSWD", "API_KEY", "APIKEY", "PRIVATE_KEY", "CREDENTIAL"].contains { upper.contains($0) }
    }

    static func unquote(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, let last = value.last else { return value }
        if first == "'" && last == "'" {
            return String(value.dropFirst().dropLast()).replacingOccurrences(of: "'\\''", with: "'")
        }
        if first == "\"" && last == "\"" {
            return String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return value
    }
}

/// Shell integration that never touches the user's own dotfiles.
public enum ShellIntegration {
    public static let commandOSC = 7702

    /// zsh reads `$ZDOTDIR/.zshenv` first; ours restores the user's ZDOTDIR and then hooks in.
    public static let zshEnv = #"""
    # Splashdown shell integration (zsh). Loaded through ZDOTDIR; your own files are read as usual.
    if [[ -n "${SPLASHDOWN_USER_ZDOTDIR+x}" ]]; then
      export ZDOTDIR="$SPLASHDOWN_USER_ZDOTDIR"
    else
      unset ZDOTDIR
    fi
    unset SPLASHDOWN_USER_ZDOTDIR
    if [[ -r "${ZDOTDIR:-$HOME}/.zshenv" ]]; then
      source "${ZDOTDIR:-$HOME}/.zshenv"
    fi
    if [[ -o interactive && -r "$SPLASHDOWN_INTEGRATION_DIR/splashdown.zsh" ]]; then
      source "$SPLASHDOWN_INTEGRATION_DIR/splashdown.zsh"
    fi
    """#

    public static let zshMain = #"""
    # Splashdown shell integration (zsh): prompt marks, working directory and live aliases.
    # Checked on every prompt and every redraw of the edit line, so it must not start a process.
    zmodload -F zsh/stat b:zstat 2>/dev/null
    _splashdown_load_vars() {
      [[ -r "$SPLASHDOWN_VARS_FILE" ]] || return 0
      local stamp
      local -A st
      if builtin zstat -H st -- "$SPLASHDOWN_VARS_FILE" 2>/dev/null; then
        stamp="$st[inode].$st[mtime].$st[size]"
      else
        stamp=$(command stat -f %i.%Fm "$SPLASHDOWN_VARS_FILE" 2>/dev/null) || return 0
      fi
      [[ "$stamp" == "$_splashdown_vars_stamp" ]] && return 0
      _splashdown_vars_stamp=$stamp
      source "$SPLASHDOWN_VARS_FILE"
    }
    # A prompt that is already on screen: load before the next key is shown and before the
    # line is handed to the parser, so a new alias works in the command being typed.
    _splashdown_zle_vars() { _splashdown_load_vars; return 0 }
    _splashdown_precmd() {
      local code=$?
      if [[ -n "$_splashdown_ran" ]]; then
        builtin printf '\e]133;D;%s\a' "$code"
        _splashdown_ran=
      fi
      # The directory as a URL path: % first, then what would end the report or break the URL.
      local _splashdown_p=${PWD//\%/%25}
      _splashdown_p=${_splashdown_p// /%20}; _splashdown_p=${_splashdown_p//[#]/%23}; _splashdown_p=${_splashdown_p//\?/%3F}
      _splashdown_p=${_splashdown_p//$'\n'/%0A}; _splashdown_p=${_splashdown_p//$'\a'/%07}; _splashdown_p=${_splashdown_p//$'\e'/%1B}
      builtin printf '\e]7;file://%s%s\a' "${HOST}" "$_splashdown_p"
      builtin printf '\e]133;A\a'
      _splashdown_load_vars
    }
    _splashdown_preexec() {
      _splashdown_ran=1
      builtin printf '\e]7702;%s\a' "$(builtin printf '%s' "$1" | command base64 | command tr -d '\n')"
      builtin printf '\e]133;C\a'
    }
    _splashdown_install() {
      precmd_functions=(${precmd_functions:#_splashdown_install})
      precmd_functions+=(_splashdown_precmd)
      preexec_functions+=(_splashdown_preexec)
      if autoload -Uz add-zle-hook-widget 2>/dev/null; then
        add-zle-hook-widget line-pre-redraw _splashdown_zle_vars 2>/dev/null
        add-zle-hook-widget line-finish _splashdown_zle_vars 2>/dev/null
      fi
      _splashdown_precmd
    }
    typeset -ga precmd_functions preexec_functions
    precmd_functions+=(_splashdown_install)
    if [[ -n "$SPLASHDOWN_CLAUDE_SETTINGS" && -r "$SPLASHDOWN_CLAUDE_SETTINGS" ]]; then
      claude() { command claude --settings "$SPLASHDOWN_CLAUDE_SETTINGS" "$@"; }
    fi
    """#

    public static let bashMain = #"""
    # Splashdown shell integration (bash). Your own startup files are read first.
    if [ -r /etc/profile ]; then . /etc/profile; fi
    for _splashdown_f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
      if [ -r "$_splashdown_f" ]; then . "$_splashdown_f"; break; fi
    done
    unset _splashdown_f
    _splashdown_load_vars() {
      [ -r "$SPLASHDOWN_VARS_FILE" ] || return 0
      local stamp
      stamp=$(command stat -f %i.%Fm "$SPLASHDOWN_VARS_FILE" 2>/dev/null) || return 0
      [ "$stamp" = "$_splashdown_vars_stamp" ] && return 0
      _splashdown_vars_stamp=$stamp
      . "$SPLASHDOWN_VARS_FILE"
    }
    _splashdown_precmd() {
      local code=$?
      if [ -n "$_splashdown_ran" ]; then builtin printf '\e]133;D;%s\a' "$code"; fi
      _splashdown_ran=1
      # The directory as a URL path: % first, then what would end the report or break the URL.
      local _splashdown_p=${PWD//\%/%25}
      _splashdown_p=${_splashdown_p// /%20}; _splashdown_p=${_splashdown_p//[#]/%23}; _splashdown_p=${_splashdown_p//\?/%3F}
      _splashdown_p=${_splashdown_p//$'\n'/%0A}; _splashdown_p=${_splashdown_p//$'\a'/%07}; _splashdown_p=${_splashdown_p//$'\e'/%1B}
      builtin printf '\e]7;file://%s%s\a' "$HOSTNAME" "$_splashdown_p"
      builtin printf '\e]133;A\a'
      _splashdown_load_vars
    }
    # Splashdown sends WINCH to the shell when aliases or variables change, so a prompt that is
    # already on screen loads them too. WINCH is ignored by anything that does not ask for it.
    if [ -z "$(trap -p WINCH)" ]; then trap '_splashdown_load_vars' WINCH; fi
    PROMPT_COMMAND="_splashdown_precmd${PROMPT_COMMAND:+;$PROMPT_COMMAND}"
    PS0='\[\e]133;C\a\]'"${PS0-}"
    if [ -n "$SPLASHDOWN_CLAUDE_SETTINGS" ] && [ -r "$SPLASHDOWN_CLAUDE_SETTINGS" ]; then
      claude() { command claude --settings "$SPLASHDOWN_CLAUDE_SETTINGS" "$@"; }
    fi
    """#

    public static let fishMain = #"""
    # Splashdown shell integration (fish).
    function _splashdown_load_vars
      test -r "$SPLASHDOWN_VARS_FILE_FISH"; or return 0
      set -l stamp (command stat -f %i.%Fm "$SPLASHDOWN_VARS_FILE_FISH" 2>/dev/null); or return 0
      test "$stamp" = "$_splashdown_vars_stamp"; and return 0
      set -g _splashdown_vars_stamp $stamp
      source "$SPLASHDOWN_VARS_FILE_FISH"
    end
    function _splashdown_prompt --on-event fish_prompt
      # Percent-encodes everything but letters, digits and /._~- (fish 3.0 and later).
      printf '\e]7;file://%s%s\a' (hostname) (string escape --style=url -- $PWD)
      printf '\e]133;A\a'
      _splashdown_load_vars
    end
    function _splashdown_winch --on-signal WINCH
      _splashdown_load_vars
    end
    function _splashdown_preexec --on-event fish_preexec
      printf '\e]7702;%s\a' (printf '%s' "$argv[1]" | command base64 | command tr -d '\n')
      printf '\e]133;C\a'
    end
    function _splashdown_postexec --on-event fish_postexec
      printf '\e]133;D;%s\a' $status
    end
    if test -n "$SPLASHDOWN_CLAUDE_SETTINGS"; and test -r "$SPLASHDOWN_CLAUDE_SETTINGS"
      function claude
        command claude --settings "$SPLASHDOWN_CLAUDE_SETTINGS" $argv
      end
    end
    """#

    static func dedent(_ text: String) -> String { text + "\n" }

    /// Writes the integration scripts into `directory`.
    public static func install(into directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory.appendingPathComponent("zsh"), withIntermediateDirectories: true)
        try AtomicFile.write(dedent(zshEnv), to: directory.appendingPathComponent("zsh/.zshenv"))
        try AtomicFile.write(dedent(zshMain), to: directory.appendingPathComponent("splashdown.zsh"))
        try AtomicFile.write(dedent(bashMain), to: directory.appendingPathComponent("splashdown.bash"))
        try AtomicFile.write(dedent(fishMain), to: directory.appendingPathComponent("splashdown.fish"))
    }

    public struct Launch: Equatable, Sendable {
        public var executable: String
        public var arguments: [String]
        public var environment: [String: String]
    }

    /// Builds the process launch for a session. `command == nil` gives an interactive login shell.
    public static func launch(shell: String, command: String?, integrationDir: String, varsFile: String,
                              baseEnvironment: [String: String]) -> Launch {
        var env = baseEnvironment
        env["SPLASHDOWN_INTEGRATION_DIR"] = integrationDir
        env["SPLASHDOWN_VARS_FILE"] = varsFile
        env["SPLASHDOWN_VARS_FILE_FISH"] = varsFile + ".fish"
        let kind = ShellKind(path: shell)
        var args: [String] = []
        switch kind {
        case .zsh:
            if let user = baseEnvironment["ZDOTDIR"] { env["SPLASHDOWN_USER_ZDOTDIR"] = user }
            env["ZDOTDIR"] = integrationDir + "/zsh"
            args = command == nil ? ["-l", "-i"] : ["-l", "-i", "-c", command!]
        case .bash:
            if let command {
                args = ["-l", "-i", "-c", command]
            } else {
                args = ["--rcfile", integrationDir + "/splashdown.bash", "-i"]
            }
        case .fish:
            let initCommand = "source \(ShellQuote.fishQuote(integrationDir + "/splashdown.fish"))"
            args = command == nil ? ["-l", "-i", "-C", initCommand] : ["-l", "-c", command!]
        case .other:
            args = command == nil ? ["-l"] : ["-l", "-c", command!]
        }
        return Launch(executable: shell, arguments: args, environment: env)
    }
}

public enum AtomicFile {
    public static func write(_ text: String, to url: URL) throws {
        try write(Data(text.utf8), to: url)
    }

    /// Writes through a temporary file in the same folder, renamed over the target, readable and
    /// writable by the owner only (0600): these files hold settings, sessions and variables.
    public static func write(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: temp.path])
        }
        do {
            // createFile applies the umask; make sure of the mode before anything is written.
            guard chmod(temp.path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
            let handle = try FileHandle(forWritingTo: temp)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }
}

/// The block Splashdown keeps in `~/.zshrc`. Its aliases and variables are what Settings shows as
/// "All terminals": Splashdown is an editor for these lines and keeps no copy of its own. It runs in every
/// zsh, Splashdown's own too: there Splashdown loads a context's entries after `.zshrc`, so those still win.
public enum ZshrcBlock {
    public static let begin = "# >>> Splashdown >>> (edit here or in Splashdown > Settings)"
    public static let end = "# <<< Splashdown <<<"

    /// The lines between the markers for these entries, in the order of `layout` (the block as it
    /// was read, see `parse`): a line whose entry is unchanged stays as written, every other line
    /// (a comment, a command, a blank) stays where it was, and entries new to the block go last.
    /// Empty when there is nothing to write.
    public static func body(aliases: [AliasEntry], env: [EnvEntry], layout: [Item] = []) -> String {
        var envLines: [String: (value: String, line: String)] = [:], aliasLines: [String: (value: String, line: String)] = [:]
        var order: [Item] = []
        for entry in writableEnv(env) {
            envLines[entry.name] = (entry.value, "export \(entry.name)=\(ShellQuote.quote(entry.value))")
            order.append(.env(entry.name, raw: ""))
        }
        for entry in writableAliases(aliases) {
            aliasLines[entry.name] = (entry.value, "alias -- \(entry.name)=\(ShellQuote.quote(entry.value))")
            order.append(.alias(entry.name, raw: ""))
        }
        var lines: [String] = []
        let managedAliases = Set(layout.compactMap { if case .alias(let name, _) = $0 { return name } else { return nil } })
        let managedEnv = Set(layout.compactMap { if case .env(let name, _) = $0 { return name } else { return nil } })
        let writtenAliases = Set(aliasLines.keys), writtenEnv = Set(envLines.keys)
        for item in layout + order {
            switch item {
            case .env(let name, let raw):
                guard let wanted = envLines.removeValue(forKey: name) else { continue }
                let asWritten = AliasEnvFile.parseEnv(raw).first?.value
                lines.append(asWritten == wanted.value ? raw : wanted.line)
            case .alias(let name, let raw):
                guard let wanted = aliasLines.removeValue(forKey: name) else { continue }
                let asWritten = AliasEnvFile.parseAliases(raw).first?.value
                lines.append(asWritten == wanted.value ? raw : wanted.line)
            case .kept(let line):
                // An earlier line for a name deleted in Settings goes with it, or the name would stay.
                if let name = Self.alias(line)?.name, managedAliases.contains(name), !writtenAliases.contains(name) { continue }
                if let name = Self.env(line)?.name, managedEnv.contains(name), !writtenEnv.contains(name) { continue }
                lines.append(line)
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// What can be a line of the block: a value on one line (one over several could not be read
    /// back line by line), and one line per name (the last entry, which wins in Settings too).
    public static func writable(_ value: String) -> Bool { !value.contains(where: \.isNewline) }
    public static func writableAliases(_ all: [AliasEntry]) -> [AliasEntry] { lastPerName(AliasEnvFile.systemAliases(all).filter { writable($0.value) }, \.name) }
    public static func writableEnv(_ all: [EnvEntry]) -> [EnvEntry] { lastPerName(AliasEnvFile.systemEnv(all).filter { writable($0.value) }, \.name) }
    static func lastPerName<T>(_ list: [T], _ name: KeyPath<T, String>) -> [T] {
        var seen = Set<String>()
        return Array(list.reversed().filter { seen.insert($0[keyPath: name]).inserted }.reversed())
    }

    /// The file with `body` in its block: added at the end, the block replaced, or taken out when
    /// `body` is empty. nil when nothing would change.
    public static func applying(body: String, to text: String) -> String? {
        if body.isEmpty { return removing(from: text) }
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        let wanted = "\(begin)\n\(body)\n\(end)".replacingOccurrences(of: "\n", with: newline)
        if let range = existing(in: text) {
            if text[range] == wanted { return nil }
            return text.replacingCharacters(in: range, with: wanted)
        }
        var result = text
        if !result.isEmpty, !(result.last?.isNewline ?? false) { result += newline }
        if !result.isEmpty { result += newline }
        return result + wanted + newline
    }

    /// The file without the block; nil when it has none.
    public static func removing(from text: String) -> String? {
        guard let range = existing(in: text) else { return nil }
        var result = text
        var upper = range.upperBound
        // Line ends as the file has them (\n, or \r\n, which Swift counts as one character).
        if upper < result.endIndex, result[upper].isNewline { upper = result.index(after: upper) }
        var lower = range.lowerBound
        // The blank line written before it goes too.
        if lower > result.startIndex, result[result.index(before: lower)].isNewline,
           result.index(before: lower) > result.startIndex, result[result.index(lower, offsetBy: -2)].isNewline {
            lower = result.index(before: lower)
        }
        result.removeSubrange(lower..<upper)
        return result
    }

    /// What is between the markers now; nil when the file has no block.
    public static func body(in text: String) -> String? {
        guard let range = existing(in: text) else { return nil }
        let inner = text[range].dropFirst(begin.count).dropLast(end.count)
        return inner.trimmingCharacters(in: .newlines)
    }

    /// A line of the block, in order: an alias or variable Splashdown manages (by name, with the line as
    /// written), or one it keeps word for word.
    public enum Item: Equatable, Sendable {
        case alias(String, raw: String)
        case env(String, raw: String)
        case kept(String)
    }

    public struct Parsed: Equatable, Sendable {
        /// The last line of each name (the one that counts); an earlier one of the same name is kept as written.
        public var aliases: [AliasEntry] = []
        public var env: [EnvEntry] = []
        /// Every line of the block, in order.
        public var layout: [Item] = []
        /// The lines Splashdown does not manage, as written.
        public var kept: [String] { layout.compactMap { if case .kept(let line) = $0 { return line } else { return nil } } }
    }

    /// A block's lines: the aliases and variables with plain values, which Splashdown manages, and every
    /// other line (a comment, a command, a value that expands `$HOME` or runs something), which it
    /// keeps word for word, since rewriting those would change what they do. All in their order.
    public static func parse(_ body: String) -> Parsed {
        var result = Parsed()
        let raws = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        // A name written twice: the last line is the one that counts in the shell, so that is the one managed.
        var lastAlias: [String: Int] = [:], lastEnv: [String: Int] = [:]
        for (index, raw) in raws.enumerated() {
            if let entry = alias(raw) { lastAlias[entry.name] = index } else if let entry = env(raw) { lastEnv[entry.name] = index }
        }
        for (index, raw) in raws.enumerated() {
            if var entry = alias(raw), lastAlias[entry.name] == index {
                entry.system = true
                result.aliases.append(entry)
                result.layout.append(.alias(entry.name, raw: raw))
            } else if var entry = env(raw), lastEnv[entry.name] == index {
                entry.system = true
                entry.secret = AliasEnvFile.looksSecret(entry.name)
                result.env.append(entry)
                result.layout.append(.env(entry.name, raw: raw))
            } else {
                // As written, indentation and blank lines and all.
                result.layout.append(.kept(raw))
            }
        }
        return result
    }

    /// The alias or variable a line sets, when it is one Splashdown can manage. Only lines written flush
    /// left: an indented one is part of something of the user's (an if), and does not apply on its own.
    static func alias(_ raw: String) -> AliasEntry? {
        raw.hasPrefix("alias ") && isPlain(raw) ? AliasEnvFile.parseAliases(raw).first : nil
    }
    static func env(_ raw: String) -> EnvEntry? {
        raw.hasPrefix("export ") && isPlain(raw) ? AliasEnvFile.parseEnv(raw).first : nil
    }

    /// Whether the value after `=` means the same once read and written again in single quotes.
    static func isPlain(_ line: String) -> Bool {
        guard let eq = line.firstIndex(of: "=") else { return false }
        // Not trimmed: `export FOO= bar` sets FOO empty and exports bar, which no value written back means.
        let value = String(line[line.index(after: eq)...])
        if value.first?.isWhitespace == true { return false }
        if value.hasPrefix("'") {
            // One quoted word, with '\'' for a quote inside, and nothing after it.
            let inner = value.dropFirst()
            guard inner.hasSuffix("'") else { return false }
            return !inner.dropLast().replacingOccurrences(of: "'\\''", with: "").contains("'")
        }
        if value.hasPrefix("\""), value.count >= 2, value.hasSuffix("\"") {
            // Inside double quotes the shell still expands $, `, \ and (in zsh) history with !.
            return !value.dropFirst().dropLast().contains { ["$", "`", "\\", "\"", "!"].contains($0) }
        }
        // Unquoted: only characters no shell does anything with (and no leading `=`, which zsh
        // expands to a command's path).
        if value.hasPrefix("=") || value.contains(":=") { return false }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-./:=@%+,")
        return value.unicodeScalars.allSatisfy { safe.contains($0) }
    }

    /// The block: from a begin marker to the end marker after it. A begin marker left without its
    /// end (the end deleted by hand) never stretches the block over the user's lines below it.
    static func existing(in text: String) -> Range<String.Index>? {
        // Each begin marker from the last up, until one is followed by an end marker before any other
        // begin: neither a begin left without its end nor an end left without its begin hides it.
        var searchEnd = text.endIndex
        while let start = text.range(of: begin, options: .backwards, range: text.startIndex..<searchEnd) {
            let rest = start.upperBound..<text.endIndex
            let nextBegin = text.range(of: begin, range: rest)?.lowerBound ?? text.endIndex
            if let stop = text.range(of: end, range: start.upperBound..<nextBegin) {
                return start.lowerBound..<stop.upperBound
            }
            searchEnd = start.lowerBound
        }
        return nil
    }
}

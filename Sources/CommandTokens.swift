import Foundation

// OCR reads l as 1 or I (and o as 0) in many code fonts, so `ls -la` arrives as
// `1s -1a`. Only shell words in a clear command context are corrected, and only
// when the swap is the single known spelling. Hashes, prose and arguments are
// left exactly as read.

private let shellCommands: Set<String> = [
    "ls", "ll", "cd", "cat", "less", "more", "head", "tail", "grep", "egrep", "rg", "find", "wc", "curl", "wget",
    "sudo", "git", "npm", "npx", "pnpm", "yarn", "node", "python", "python3", "pip", "pip3", "brew", "make",
    "ssh", "scp", "rsync", "tar", "chmod", "chown", "mkdir", "rmdir", "rm", "cp", "mv", "ln", "echo", "printf",
    "export", "source", "touch", "sed", "awk", "sort", "uniq", "xargs", "kill", "ps", "top", "df", "du", "open",
    "which", "man", "docker", "kubectl", "swift", "swiftc", "xcodebuild", "lsof", "launchctl", "defaults", "diff",
    "env", "time", "nohup", "exec", "watch", "tee", "clear", "history", "alias", "unzip", "zip", "gzip", "go",
    "cargo", "rustc", "ruby", "gem", "bundle", "java", "javac", "code", "vim", "nano", "pwd", "whoami", "ping",
]

// Commands whose next word is another command.
private let prefixCommands: Set<String> = ["sudo", "xargs", "time", "env", "nohup", "exec", "watch"]

private let gitSubcommands: Set<String> = [
    "log", "pull", "push", "clone", "init", "status", "diff", "add", "commit", "checkout", "switch", "branch",
    "merge", "rebase", "fetch", "reset", "restore", "stash", "tag", "show", "blame", "remote", "config", "help",
    "revert", "clean", "worktree", "bisect", "reflog", "ls-files", "mv", "rm", "cherry-pick", "describe",
]

// Short flags per command. `ls -1` is deliberately absent: `ls -l` is far more
// common and OCR reads it as `-1`. head/tail/git take numeric flags and are absent.
private let commandFlags: [String: Set<String>] = [
    "ls": ["-l", "-la", "-al", "-lah", "-alh", "-lha", "-hal", "-lh", "-hl", "-lt", "-ltr", "-lrt", "-latr", "-ltra",
           "-lart", "-lS", "-lF", "-lG", "-ld", "-a", "-A", "-R", "-F", "-G", "-d", "-S", "-t", "-r", "-h"],
    "ll": ["-a", "-h", "-t", "-r"],
    "wc": ["-l", "-w", "-c", "-m"],
    "grep": ["-l", "-L", "-i", "-n", "-r", "-rn", "-rl", "-ril", "-rli", "-rni", "-rin", "-nr", "-in", "-ni", "-il",
             "-li", "-v", "-E", "-F", "-o", "-w", "-c", "-I", "-R", "-h", "-H"],
    "rg": ["-l", "-i", "-n", "-w", "-v", "-F", "-L", "-g", "-t"],
    "curl": ["-fsSL", "-sSL", "-fsL", "-sL", "-L", "-I", "-o", "-O", "-s", "-S", "-f", "-X", "-H", "-d", "-v", "-k", "-i"],
    "tar": ["-xzf", "-czf", "-xf", "-cf", "-tf", "-tzf", "-xvf", "-cvf", "-xzvf", "-czvf", "-xjf"],
    "ln": ["-s", "-sf", "-sfn"],
]

private let fileExtensions: Set<String> = [
    "log", "yml", "yaml", "json", "lock", "plist", "toml", "xml", "html", "sql", "conf", "cfg", "local", "zsh",
    "zshrc", "bashrc", "profile", "tool", "png", "jpg", "pdf", "lst", "py", "js", "ts", "sh", "md", "txt", "swift",
]

private let separators: Set<String> = ["|", "||", "&&", ";"]
private let prompts: Set<String> = ["$", "%", "#", "❯", "➜", ">", "›"]

private func isConfusable(_ character: Character) -> Bool { "1I|0O".contains(character) }

// The single spelling in `words` that the token matches up to l/1/I/| and o/0/O.
private func repaired(_ token: String, from words: Set<String>) -> String? {
    guard !words.contains(token), token.contains(where: isConfusable) else { return nil }
    let key = String(token.map(confusableCanonical))
    let matches = words.filter { $0.count == token.count && String($0.map(confusableCanonical)) == key }
    return matches.count == 1 ? matches.first : nil
}

/// Corrects l/1/I and o/0 confusions in shell command words of one visual line.
func correctCommandTokens(_ tokens: [String]) -> [String] {
    // OCR can glue the prompt to the command (`$git`); correct it as two words.
    if let first = tokens.first, first.count > 1, let mark = first.first, prompts.contains(String(mark)) {
        let split = correctCommandTokens([String(mark), String(first.dropFirst())] + tokens.dropFirst())
        return [split[0] + split[1]] + split.dropFirst(2)
    }
    var result = tokens
    var index = 0
    var prompted = false
    if let first = tokens.first, prompts.contains(first) { prompted = true; index = 1 }
    var atCommand = true
    var command: String?
    var argumentIndex = 0
    while index < result.count {
        let token = result[index]
        defer { index += 1 }
        if separators.contains(token) {
            atCommand = true
            command = nil
            continue
        }
        if atCommand {
            atCommand = false
            argumentIndex = 0
            let next = index + 1 < result.count ? result[index + 1] : ""
            let argumentFollows = ["-", "~", "/", "./", "../"].contains { next.hasPrefix($0) }
            // A bare line start needs an option or path after it, so prose such
            // as "Is it ready" is never rewritten.
            let context = prompted || index > (prompted ? 1 : 0) || argumentFollows
            if shellCommands.contains(token) {
                command = token
            } else if context, let fixed = repaired(token, from: shellCommands) {
                result[index] = fixed
                command = fixed
            } else {
                command = nil
                // Not a command line we recognize: leave the rest untouched.
                if !prompted && index == 0 { return result }
            }
            if let command, prefixCommands.contains(command) { atCommand = true }
            continue
        }
        guard let command else { continue }
        argumentIndex += 1
        if command == "git", argumentIndex == 1, !token.hasPrefix("-") {
            if let fixed = repaired(token, from: gitSubcommands) { result[index] = fixed }
            continue
        }
        if token.hasPrefix("-"), !token.hasPrefix("--") {
            if let flags = commandFlags[command], let fixed = repaired(token, from: flags) { result[index] = fixed }
            continue
        }
        // file.1og -> file.log, only for a known extension after the last period.
        if let dot = token.lastIndex(of: "."), dot != token.startIndex {
            let ext = String(token[token.index(after: dot)...])
            if let fixed = repaired(ext, from: fileExtensions) {
                result[index] = String(token[...dot]) + fixed
            }
        }
    }
    return result
}

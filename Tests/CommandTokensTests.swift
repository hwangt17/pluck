import Foundation

// Run: ./test.sh
@main enum CommandTokensTests {
    static func fixed(_ line: String) -> String {
        correctCommandTokens(line.split(separator: " ").map(String.init)).joined(separator: " ")
    }
    static func main() {
        let repaired = [("$ 1s -1a ~/code", "$ ls -la ~/code"), ("$ Is -la", "$ ls -la"), ("1s -1a", "ls -la"),
                        ("$ git 1og --oneline -n 5", "$ git log --oneline -n 5"), ("cat src/a | wc -1", "cat src/a | wc -l"),
                        ("$ grep -rn TODO src/ | wc -1", "$ grep -rn TODO src/ | wc -l"), ("1s -1", "ls -l"),
                        ("sudo 1s -la /", "sudo ls -la /"), ("$ cat file.1og", "$ cat file.log"), ("$ tail -f app.1og", "$ tail -f app.log"), ("$git 1og -n 5", "$git log -n 5"), ("$1s -1a", "$ls -la")]
        for (input, expected) in repaired {
            precondition(fixed(input) == expected, "\(input) -> \(fixed(input)), expected \(expected)")
        }
        // Valid commands, prose and identifiers must come through unchanged.
        for unchanged in ["sleep 1s", "head -1 notes.txt", "git log -1", "Is it ready", "Is this 1 or I?",
                          "commit 9f1c0e7a3b4d511I00", "token=xk_1111009", "$ echo 10 > out.txt", "ls -la", "v1.10",
                          "$ grep -I pattern", "I said 1s", "$ git show 9f1c0e7"] {
            precondition(fixed(unchanged) == unchanged, "\(unchanged) changed to \(fixed(unchanged))")
        }
        precondition(foldingCyrillicLookalikes(["Dec", "з", "11:44"]) == ["Dec", "3", "11:44"])
        precondition(foldingCyrillicLookalikes(["Привет", "з", "мир"]) == ["Привет", "з", "мир"])
        print("Command token tests passed")
    }
}

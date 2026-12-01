import Foundation

extension Git {
    public struct Worktree: Sendable {
        public let path: String
        public let head: String?
        public let branch: String?
        public let isLocked: Bool
        public let isPrunable: Bool
        public let isMain: Bool
    }

    public static func worktrees() throws -> [Worktree] {
        let args = ["worktree", "list", "--porcelain", "-z"]
        let output = try run(args)

        var records: [[Substring]] = []
        var record: [Substring] = []
        for field in output.split(separator: "\0", omittingEmptySubsequences: false) {
            if field.isEmpty {
                if !record.isEmpty {
                    records.append(record)
                    record = []
                }
            } else {
                record.append(field)
            }
        }
        if !record.isEmpty { records.append(record) }

        return try records.enumerated().map { index, fields in
            var values: [String: String] = [:]
            for field in fields {
                let parts = field.split(separator: " ", maxSplits: 1)
                if parts.count == 2 {
                    values[String(parts[0])] = String(parts[1])
                }
            }
            let isBare = fields.contains { $0 == "bare" }
            guard let path = values["worktree"], !path.isEmpty, values["HEAD"] != nil || isBare
            else {
                throw GitError.commandFailed(
                    args: args,
                    message: "unexpected record '\(fields.joined(separator: " "))'")
            }
            guard !path.contains("\u{FFFD}") else {
                throw GitError.commandFailed(
                    args: args, message: "a worktree path is not valid UTF-8; refusing to guess at it")
            }
            let refPrefix = "refs/heads/"
            let branch = values["branch"].map { ref in
                ref.hasPrefix(refPrefix) ? String(ref.dropFirst(refPrefix.count)) : ref
            }
            return Worktree(
                path: path,
                head: values["HEAD"],
                branch: branch,
                isLocked: fields.contains { $0 == "locked" || $0.hasPrefix("locked ") },
                isPrunable: fields.contains { $0 == "prunable" || $0.hasPrefix("prunable ") },
                isMain: index == 0)
        }
    }

    public struct WorktreeStatus: Sendable {
        public let hasChanges: Bool
        public let hasIgnored: Bool
    }

    public static func worktreeStatus(path: String) -> WorktreeStatus? {
        guard
            let result = try? capture([
                "-C", path, "status", "--porcelain", "--untracked-files=normal", "--ignored=matching",
            ]),
            result.status == 0,
            result.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        var hasChanges = false
        var hasIgnored = false
        for line in result.stdout.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("!!") {
                hasIgnored = true
            } else {
                hasChanges = true
            }
        }
        return WorktreeStatus(hasChanges: hasChanges, hasIgnored: hasIgnored)
    }

    public static func removeWorktree(path: String) -> Result {
        (try? capture(["worktree", "remove", "--", path]))
            ?? Result(status: 1, stdout: "", stderr: "could not run git worktree remove \(path)")
    }

    public static func topLevelPath() -> String? {
        guard let result = try? capture(["rev-parse", "--show-toplevel"]), result.status == 0
        else { return nil }
        let bytes = Array(result.stdout.utf8)
        let content = bytes.last == 0x0A ? bytes.dropLast() : bytes[...]
        let path = String(decoding: content, as: UTF8.self)
        return path.isEmpty ? nil : path
    }

    public static func isBareRepository() -> Bool {
        guard let result = try? capture(["rev-parse", "--is-bare-repository"]), result.status == 0
        else { return false }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    public static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

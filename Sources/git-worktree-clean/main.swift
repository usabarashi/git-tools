import Darwin  // isatty
import Foundation
import GitCore

let helpText = """
git-worktree-clean — remove worktrees whose branch is already integrated into
the default branch, including squash-merged ones, plus branches merged
anywhere via a GitHub pull request.

USAGE:
    git worktree-clean [--dry-run] [--no-fetch] [--no-gh] [--include-ignored]
                       [--yes] [--help]

    Judges the branch checked out in every linked worktree against the remote
    default branch (origin/HEAD), with the same rules as `git branch-clean`:

      - merged           tip is an ancestor of the default branch
      - patch-equivalent the branch diff already exists (squash-merged)
      - no-diff          the branch has no net change since its merge-base
      - pr-merged        a GitHub pull request under this branch's name was
                         merged (per `gh pr list`, into ANY branch) and the
                         branch has no commits beyond that merged commit

    The first three are content-based: the work is already on the default
    branch, however it got there. `pr-merged` is weaker — it fires whenever a
    pull request under the branch's name was merged into any branch at all —
    and is trusted only when the worktree has no commits beyond the exact
    commit GitHub merged. Only the 500 most recently merged pull requests are
    considered. Pass --no-gh to disable this check and keep detection strictly
    content-based.

    Never removed, even when the branch is integrated:

      - the main working tree, and the one this command runs in
      - worktrees with uncommitted changes or untracked files
      - worktrees holding only ignored files, unless --include-ignored:
        `git worktree remove` deletes those without warning, which is fine for
        build output and not for a local .env
      - locked worktrees (unlock first: git worktree unlock <path>)
      - detached HEADs — there is no branch to judge
      - stale entries whose directory is already gone (clear them with
        `git worktree prune`)
      - worktrees that contain another registered worktree: removing the
        parent would delete that child's directory without ever checking
        whether it is dirty or locked, so remove the inner one first. Only
        worktrees of this repository are known here; another repository's
        checkout nested under an ignored path counts as ignored content

    Removal uses `git worktree remove` without --force, and every candidate is
    re-checked — branch, HEAD, lock, nested worktrees and working tree status —
    right before it is removed. A worktree that gained uncommitted or ignored
    files while you were deciding is therefore skipped, not deleted; the
    working tree is scanned first, then the worktree list is re-read last thing
    before the removal. That last check and the removal are still not atomic: a
    file or a worktree created in that final window can still be lost.

    Branches are kept: a removed worktree's branch remains, so no commit is
    lost and `git branch-clean` can delete it afterwards. Recreate a removed
    worktree with `git worktree add <path> <branch>`.

    Requires git 2.36+ (for `git worktree list -z`).

OPTIONS:
    --dry-run          List candidates and exit without removing. Note this
                       still fetches unless --no-fetch is given.
    --no-fetch         Skip the `git fetch --prune` that refreshes origin first.
    --no-gh            Skip the `gh pr list` pull-request check.
    --include-ignored  Remove worktrees whose only unsaved content is ignored
                       files (build output, .env, ...). They are deleted.
    --yes, -y          Remove without the confirmation prompt (for scripts).
    -h, --help         Show this help.

EXIT CODES:
    0  nothing to do, or every candidate was removed
    1  an error occurred, or some candidates could not be removed
"""

func fail(_ message: String) -> Never {
    try? FileHandle.standardError.write(contentsOf: Data("error: \(message)\n".utf8))
    exit(1)
}

func note(_ message: String) {
    try? FileHandle.standardError.write(contentsOf: Data("\(message)\n".utf8))
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.contains("--help") || arguments.contains("-h") {
    print(helpText)
    exit(0)
}
let isDryRun = arguments.contains("--dry-run")
let skipFetch = arguments.contains("--no-fetch")
let skipGitHub = arguments.contains("--no-gh")
let includeIgnored = arguments.contains("--include-ignored")
let assumeYes = arguments.contains("--yes") || arguments.contains("-y")

let recognizedOptions: Set<String> = [
    "--dry-run", "--no-fetch", "--no-gh", "--include-ignored", "--yes", "-y",
]
for argument in arguments where !recognizedOptions.contains(argument) {
    fail("unknown option '\(argument)'. See --help")
}

if !skipFetch {
    note("fetching origin…")
    do {
        try Git.fetchPrune()
    } catch {
        fail("fetch failed (\(error)); re-run with --no-fetch to judge against current local refs")
    }
}

guard let defaultBranch = Git.defaultBranch() else {
    fail(
        "could not determine the default branch. Set it with `git remote set-head origin --auto`")
}
let base = "refs/remotes/origin/\(defaultBranch)"
let baseLabel = "origin/\(defaultBranch)"

guard Git.commitExists(base) else {
    fail(
        "\(baseLabel) does not resolve to a commit (origin/HEAD may be dangling). Run `git fetch` or `git remote set-head origin --auto`"
    )
}

var protectedBranches: Set<String> = ["main", "master", "develop", defaultBranch]

let worktrees: [Git.Worktree]
do {
    worktrees = try Git.worktrees()
} catch {
    fail("could not list worktrees (\(error))")
}

let currentPath: String?
if let topLevel = Git.topLevelPath() {
    currentPath = Git.canonicalPath(topLevel)
} else if Git.isBareRepository() {
    currentPath = nil
} else {
    fail("could not determine the current working tree; refusing to remove anything")
}

var mergedPullRequestHeads: [String: Set<GitHub.MergedPullRequestHead>]? = nil
if !skipGitHub {
    if let mergedPullRequests = GitHub.mergedPullRequests() {
        mergedPullRequestHeads = mergedPullRequests.heads
        if mergedPullRequests.truncated {
            note("gh pr list hit its query limit; an older merged pull request may go unmatched")
        }
    } else {
        note(
            "gh unavailable, unauthenticated, or no GitHub remote; skipping the pull-request check "
                + "(pass --no-gh to silence this)")
    }
}

struct Candidate {
    let path: String
    let branch: String
    let head: String
    let tip: String
    let reason: CleanReason
}

func nestedWorktree(inside path: String, among all: [Git.Worktree]) -> String? {
    let prefix = Git.canonicalPath(path) + "/"
    for other in all where other.path != path {
        if Git.canonicalPath(other.path).hasPrefix(prefix) { return other.path }
    }
    return nil
}

func listingBlocker(for worktree: Git.Worktree, among all: [Git.Worktree]) -> String? {
    if worktree.isMain { return "this is the main working tree" }
    if let currentPath, Git.canonicalPath(worktree.path) == currentPath {
        return "this is the current working tree"
    }
    if worktree.isLocked { return "locked; unlock it with `git worktree unlock <path>` first" }
    if worktree.isPrunable {
        return "its directory is already gone; `git worktree prune` clears it"
    }
    if let nested = nestedWorktree(inside: worktree.path, among: all) {
        return "contains another worktree (\(nested)); remove that one first"
    }
    return nil
}

func statusBlocker(forPath path: String) -> String? {
    guard let status = Git.worktreeStatus(path: path) else {
        return "could not read its status; is the directory intact?"
    }
    if status.hasChanges { return "uncommitted changes or untracked files" }
    if status.hasIgnored && !includeIgnored {
        return "holds ignored files (build output, .env, ...); "
            + "pass --include-ignored to remove it anyway"
    }
    return nil
}

var candidates: [Candidate] = []
var skipped: [(path: String, reason: String)] = []

for worktree in worktrees {
    guard let branch = worktree.branch, let head = worktree.head else { continue }
    if protectedBranches.contains(branch) { continue }
    if branch.hasPrefix("release/") { continue }
    guard
        let reason = BranchCleaner.integrationReason(
            branchRef: "refs/heads/\(branch)", base: base,
            mergedPullRequestHeads: mergedPullRequestHeads,
            defaultBranchName: defaultBranch)
    else { continue }

    if let blocker = listingBlocker(for: worktree, among: worktrees) ?? statusBlocker(forPath: worktree.path) {
        skipped.append((worktree.path, blocker))
    } else {
        candidates.append(
            Candidate(
                path: worktree.path, branch: branch, head: head,
                tip: String(head.prefix(7)), reason: reason))
    }
}

if !skipped.isEmpty {
    print("Skipped (integrated, but not removed):\n")
    for entry in skipped {
        print("  \(entry.path)")
        print("      \(entry.reason)")
    }
    print("")
}

if candidates.isEmpty {
    print(
        "Nothing to remove — no worktree is on a clean branch integrated into \(baseLabel), "
            + "and none matched a merged GitHub pull request.")
    exit(0)
}

print(
    "Worktrees ready to remove (branches integrated into \(baseLabel), "
        + "or merged via a GitHub pull request):\n")
for candidate in candidates {
    print("  \(candidate.path)")
    print("      \(candidate.branch)  \(candidate.tip)  \(candidate.reason.explanation(base: baseLabel))")
}
print("\nBranches are kept: recreate a worktree with `git worktree add <path> <branch>`.")

if isDryRun {
    print("\n--dry-run: nothing removed.")
    exit(0)
}

if !assumeYes {
    guard isatty(FileHandle.standardInput.fileDescriptor) != 0 else {
        fail("stdin is not a terminal; re-run with --yes to remove non-interactively")
    }
    print("\nRemove these \(candidates.count) worktree(s)? [y/N] ", terminator: "")
    let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    guard answer == "y" || answer == "yes" else {
        print("Aborted; nothing removed.")
        exit(0)
    }
}

var removed = 0
var failed = 0
for candidate in candidates {
    if let blocker = statusBlocker(forPath: candidate.path) {
        note("skipped \(candidate.path): \(blocker)")
        failed += 1
        continue
    }
    let latest: [Git.Worktree]
    do {
        latest = try Git.worktrees()
    } catch {
        note("skipped \(candidate.path): could not re-read the worktree list (\(error))")
        failed += 1
        continue
    }
    guard let entry = latest.first(where: { $0.path == candidate.path }),
        entry.branch == candidate.branch, entry.head == candidate.head
    else {
        note("skipped \(candidate.path): its checkout changed since it was reviewed")
        failed += 1
        continue
    }
    if let blocker = listingBlocker(for: entry, among: latest) {
        note("skipped \(candidate.path): \(blocker)")
        failed += 1
        continue
    }
    let result = Git.removeWorktree(path: candidate.path)
    if result.status == 0 {
        print("removed \(candidate.path) (\(candidate.branch) \(candidate.tip))")
        removed += 1
    } else {
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        note("skipped \(candidate.path): \(detail.isEmpty ? "git worktree remove failed" : detail)")
        failed += 1
    }
}

if failed > 0 {
    fail("removed \(removed) worktree(s); \(failed) could not be removed")
}
print("removed \(removed) worktree(s). Their branches remain; run `git branch-clean` to delete them.")

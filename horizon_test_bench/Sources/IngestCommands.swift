/*
 IngestCommands.swift — `horizon_test_bench ingest review|accept|reject`.
*/

import Foundation
import ArgumentParser

struct IngestCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ingest",
        abstract: "Review incoming horizon corpus submissions and accept or reject them",
        subcommands: [IngestDebugHashCommand.self, IngestReviewCommand.self, IngestAcceptCommand.self, IngestRejectCommand.self]
    )
}

struct IngestRootOption: ParsableArguments {
    @Option(name: .long, help: "Corpus root (default: $STAR_HORIZON_CORPUS, else /mammoth/star_horizon_test_data)")
    var root: String?

    var path: String { CorpusLoader.resolveRoot(option: root) }
}

struct IngestReviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "review",
        abstract: "Check every incoming submission; write overlay PNGs and review.html"
    )

    @OptionGroup var corpus: IngestRootOption

    @Option(name: .long, help: "Write overlays and review.html here instead of <root>/incoming")
    var out: String?

    @Option(name: .long, help: "Review only this submission id; review.html is not rewritten")
    var only: String?

    func run() throws {
        try IngestReview.run(root: corpus.path, out: out, only: only)
    }
}

struct IngestAcceptCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "accept",
        abstract: "Check a submission, move it into corpus/ and add it to the manifest"
    )

    @Argument(help: "Submission id (folder name under incoming/)")
    var id: String

    @Option(name: .long, help: "exact or approximate (default: what submission.json says)")
    var precision: String?

    @Option(name: .long, help: "Comma separated scene tags to add")
    var tags: String?

    @OptionGroup var corpus: IngestRootOption

    @Option(name: .long, help: "Manifest (default: horizon_test_bench/corpus/manifest.json)")
    var manifest: String?

    @Flag(name: .long, help: "Accept despite hard check failures")
    var force = false

    @Flag(name: .long, help: "Keep the submission's own scene group even when it is the same footage as a corpus sample")
    var separateGroup = false

    func run() throws {
        let list = (tags ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try Ingest.accept(
            id: id, root: corpus.path,
            manifestPath: manifest ?? CorpusLoader.defaultManifestPath,
            precision: precision, tags: list, force: force, separateGroup: separateGroup)
    }
}

struct IngestRejectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reject",
        abstract: "Delete an incoming submission and log why"
    )

    @Argument(help: "Submission id (folder name under incoming/)")
    var id: String

    @Option(name: .long, help: "Why, for incoming/rejected.log")
    var reason: String?

    @OptionGroup var corpus: IngestRootOption

    func run() throws {
        try Ingest.reject(id: id, root: corpus.path, reason: reason)
        print("rejected \(id)")
    }
}

struct IngestDebugHashCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "debughash")
    @Option var root: String
    func run() throws {
        let all = CorpusHashes.load(root: root)
        let ids = all.keys.sorted()
        for id in ids { print("DBG sample \(id) \(all[id]!.count) hashes") }
        for (i, a) in ids.enumerated() {
            for b in ids[(i + 1)...] {
                let d = all[a]!.flatMap { x in all[b]!.map { x.distance(to: $0) } }.min() ?? -1
                print("DBG pair \(a) \(b) min \(d)")
            }
        }
    }
}

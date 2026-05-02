import ArgumentParser
import Foundation

@main
struct IDDRoute: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "idd-route",
        abstract: "Data-driven agent routing for IDD methodology.",
        discussion: """
        Records each IDD verify outcome to JSONL, aggregates by (agent, complexity,
        scope_class) bucket with exponential decay, recommends agent for new issues.

        Skill integration: idd-verify calls `record`; idd-close calls `update-outcome`;
        idd-diagnose calls `recommend`. See PsychQuant/issue-driven-development for
        the consuming plugins.
        """,
        version: "0.3.0",
        subcommands: [
            Record.self,
            UpdateOutcome.self,
            Recommend.self,
            Backfill.self,
            Stats.self,
            Summarize.self,
        ]
    )
}

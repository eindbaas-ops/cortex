import Foundation

/// The five functional areas of CORTEX, plus the capture inbox.
public enum Area: String, CaseIterable, Codable, Sendable, Identifiable {
    case inbox, strategy, opportunities, knowledge, ventures, learning

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .strategy: "Strategy"
        case .opportunities: "Opportunities"
        case .knowledge: "Knowledge"
        case .ventures: "Ventures"
        case .learning: "Learning"
        }
    }

    public var kinds: [RecordKind] { RecordKind.allCases.filter { $0.area == self } }
}

/// Every record in CORTEX has a kind. Kinds can be changed at any time, so information
/// can be captured first (as a `.note`) and categorised later.
public enum RecordKind: String, CaseIterable, Codable, Sendable, Identifiable {
    // Inbox
    case note
    // Strategy (dashboard)
    case objective, project, action
    // Opportunity register
    case opportunity, organisation, challenge, consultation, tender
    // Knowledge capture
    case idea, research, insight
    // Venture management
    case venture, hypothesis, valueProposition, experiment, decision
    // Learning tracker
    case course, certification, competency

    public var id: String { rawValue }

    public var area: Area {
        switch self {
        case .note: .inbox
        case .objective, .project, .action: .strategy
        case .opportunity, .organisation, .challenge, .consultation, .tender: .opportunities
        case .idea, .research, .insight: .knowledge
        case .venture, .hypothesis, .valueProposition, .experiment, .decision: .ventures
        case .course, .certification, .competency: .learning
        }
    }

    public var title: String {
        switch self {
        case .note: "Note"
        case .objective: "Objective"
        case .project: "Project"
        case .action: "Action"
        case .opportunity: "Opportunity"
        case .organisation: "Organisation"
        case .challenge: "Industry Challenge"
        case .consultation: "Market Consultation"
        case .tender: "Tender"
        case .idea: "Idea"
        case .research: "Research Finding"
        case .insight: "Insight"
        case .venture: "Venture"
        case .hypothesis: "Hypothesis"
        case .valueProposition: "Value Proposition"
        case .experiment: "Experiment"
        case .decision: "Decision"
        case .course: "Course"
        case .certification: "Certification"
        case .competency: "Competency"
        }
    }

    public var pluralTitle: String {
        switch self {
        case .note: "Notes"
        case .opportunity: "Opportunities"
        case .research: "Research"
        case .competency: "Competencies"
        case .hypothesis: "Hypotheses"
        default: title + "s"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .note: "tray"
        case .objective: "scope"
        case .project: "folder"
        case .action: "checkmark.circle"
        case .opportunity: "sparkles"
        case .organisation: "building.2"
        case .challenge: "exclamationmark.triangle"
        case .consultation: "bubble.left.and.bubble.right"
        case .tender: "doc.text.magnifyingglass"
        case .idea: "lightbulb"
        case .research: "magnifyingglass"
        case .insight: "brain"
        case .venture: "paperplane"
        case .hypothesis: "questionmark.diamond"
        case .valueProposition: "gift"
        case .experiment: "flask"
        case .decision: "signpost.right"
        case .course: "graduationcap"
        case .certification: "rosette"
        case .competency: "chart.bar"
        }
    }

    /// Workflow states. The first is the default; `doneStatuses` mark closed work.
    public var statuses: [String] {
        switch self {
        case .note, .idea, .research, .insight: ["Captured", "Developing", "Processed", "Archived"]
        case .objective: ["Active", "On hold", "Achieved", "Abandoned"]
        case .project: ["Planned", "Active", "On hold", "Completed", "Cancelled"]
        case .action: ["Next", "Waiting", "Someday", "Done"]
        case .opportunity: ["Identified", "Qualifying", "Pursuing", "Submitted", "Won", "Lost", "Declined"]
        case .organisation: ["Prospect", "Contact", "Partner", "Client", "Competitor"]
        case .challenge: ["Observed", "Investigating", "Addressed"]
        case .consultation: ["Open", "Responded", "Closed"]
        case .tender: ["Watching", "Bid / no-bid", "Preparing", "Submitted", "Awarded", "Lost", "No bid"]
        case .venture: ["Exploring", "Validating", "Building", "Paused", "Stopped"]
        case .hypothesis: ["Untested", "Testing", "Validated", "Invalidated"]
        case .valueProposition: ["Draft", "Testing", "Validated", "Retired"]
        case .experiment: ["Designed", "Running", "Concluded"]
        case .decision: ["Proposed", "Decided", "Reversed"]
        case .course: ["Planned", "In progress", "Completed", "Dropped"]
        case .certification: ["Planned", "Studying", "Scheduled", "Certified", "Expired"]
        case .competency: ["Novice", "Developing", "Proficient", "Expert"]
        }
    }

    public var defaultStatus: String { statuses[0] }

    public var doneStatuses: Set<String> {
        Set(["Archived", "Processed", "Achieved", "Abandoned", "Completed", "Cancelled", "Done",
         "Won", "Lost", "Declined", "Addressed", "Closed", "Awarded", "No bid", "Stopped",
         "Validated", "Invalidated", "Retired", "Concluded", "Reversed", "Dropped", "Certified", "Expired"])
            .intersection(statuses)
    }

    /// Kind-specific structured fields, stored as key/value text.
    public var fields: [FieldSpec] {
        switch self {
        case .objective: [.init("horizon", "Horizon"), .init("measure", "Success measure")]
        case .project: [.init("outcome", "Outcome")]
        case .action: [.init("context", "Context"), .init("effort", "Effort")]
        case .opportunity: [.init("value", "Estimated value"), .init("source", "Source"),
                            .init("probability", "Probability %"), .init("url", "URL", .url)]
        case .organisation: [.init("sector", "Sector"), .init("contact", "Key contact"),
                             .init("website", "Website", .url), .init("location", "Location")]
        case .challenge: [.init("industry", "Industry"), .init("impact", "Impact")]
        case .consultation: [.init("issuer", "Issuer"), .init("reference", "Reference"), .init("url", "URL", .url)]
        case .tender: [.init("buyer", "Contracting authority"), .init("reference", "Reference"),
                       .init("value", "Contract value"), .init("procedure", "Procedure"),
                       .init("cpv", "CPV codes"), .init("url", "URL", .url)]
        case .idea: [.init("trigger", "Trigger")]
        case .research: [.init("source", "Source"), .init("url", "URL", .url), .init("confidence", "Confidence")]
        case .insight: [.init("implication", "Implication")]
        case .venture: [.init("problem", "Problem"), .init("customer", "Target customer"),
                        .init("model", "Business model")]
        case .hypothesis: [.init("belief", "We believe that…"), .init("evidence", "We'll know we're right when…"),
                           .init("risk", "Risk level")]
        case .valueProposition: [.init("customer", "Customer segment"), .init("job", "Job to be done"),
                                 .init("pain", "Pains relieved"), .init("gain", "Gains created")]
        case .experiment: [.init("method", "Method"), .init("metric", "Metric"),
                           .init("threshold", "Success threshold"), .init("result", "Result")]
        case .decision: [.init("options", "Options considered"), .init("rationale", "Rationale")]
        case .course: [.init("provider", "Provider"), .init("credits", "Credits / ECTS"),
                       .init("progress", "Progress %"), .init("url", "URL", .url)]
        case .certification: [.init("issuer", "Issuer"), .init("credentialID", "Credential ID"),
                              .init("expires", "Expires")]
        case .competency: [.init("target", "Target level"), .init("evidence", "Evidence")]
        case .note: []
        }
    }

    /// Accepts the raw value, title or plural (case-insensitive), plus a few shorthands.
    public init?(loose text: String) {
        let t = text.lowercased().trimmingCharacters(in: .whitespaces)
        let aliases: [String: RecordKind] = [
            "todo": .action, "task": .action, "next": .action, "goal": .objective,
            "opp": .opportunity, "org": .organisation, "organization": .organisation,
            "vp": .valueProposition, "value prop": .valueProposition, "valueprop": .valueProposition,
            "exp": .experiment, "hyp": .hypothesis, "cert": .certification, "skill": .competency,
            "finding": .research,
        ]
        if let k = aliases[t] { self = k; return }
        guard let k = RecordKind.allCases.first(where: {
            $0.rawValue.lowercased() == t || $0.title.lowercased() == t || $0.pluralTitle.lowercased() == t
        }) else { return nil }
        self = k
    }
}

public struct FieldSpec: Hashable, Sendable {
    public enum FieldType: Sendable { case text, url }
    public let key: String
    public let label: String
    public let type: FieldType

    public init(_ key: String, _ label: String, _ type: FieldType = .text) {
        self.key = key
        self.label = label
        self.type = type
    }
}

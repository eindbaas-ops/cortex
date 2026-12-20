import Foundation

/// Workspaces of CORTEX. The research areas come first; the original strategy and venture
/// areas are kept as a secondary workspace so earlier records keep working unchanged.
public enum Area: String, CaseIterable, Codable, Sendable, Identifiable {
    case inbox, research, library, atlas, writing, education
    // Secondary workspace (CORTEX 1.0)
    case strategy, opportunities, ventures, knowledge

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .inbox: "Inbox"
        case .research: "Research"
        case .library: "Library"
        case .atlas: "Knowledge Atlas"
        case .writing: "Writing"
        case .education: "Education"
        case .strategy: "Strategy"
        case .opportunities: "Opportunities"
        case .ventures: "Ventures"
        case .knowledge: "Knowledge"
        }
    }

    /// Part of the secondary "Strategy & Ventures" workspace.
    public var isSecondary: Bool { [.strategy, .opportunities, .ventures, .knowledge].contains(self) }

    public static var primary: [Area] { allCases.filter { !$0.isSecondary } }
    public static var secondary: [Area] { allCases.filter(\.isSecondary) }

    public var kinds: [RecordKind] { RecordKind.allCases.filter { $0.area == self } }
}

/// Every record in CORTEX has a kind. Kinds can be changed at any time, so information
/// can be captured first (as a `.note`) and categorised later.
///
/// Raw values are stored in the database and in exported Markdown: never rename one.
public enum RecordKind: String, CaseIterable, Codable, Sendable, Identifiable {
    // Inbox
    case note, idea, quotation, weblink
    // Research
    case dossier, question, researchHypothesis, framework, methodology, finding, counterargument, caseStudy
    case convergencePoint, investmentThesis
    // Library
    case source, annotation
    // Knowledge Atlas
    case author, theory, concept, organisation, industry, process, market, regulation, technology, claim
    // Writing
    case manuscript, publication, newsletterEdition
    // Education
    case course, studyUnit, certification, competency
    // Secondary workspace: strategy, opportunities, ventures, market knowledge
    case objective, project, action
    case opportunity, challenge, consultation, tender
    case venture, hypothesis, valueProposition, experiment, decision
    case research, insight

    public var id: String { rawValue }

    public var area: Area {
        switch self {
        case .note, .idea, .quotation, .weblink: .inbox
        case .dossier, .question, .researchHypothesis, .framework, .methodology, .finding, .counterargument, .caseStudy,
             .convergencePoint, .investmentThesis: .research
        case .source, .annotation: .library
        case .author, .theory, .concept, .organisation, .industry, .process, .market, .regulation, .technology, .claim: .atlas
        case .manuscript, .publication, .newsletterEdition: .writing
        case .course, .studyUnit, .certification, .competency: .education
        case .objective, .project, .action: .strategy
        case .opportunity, .challenge, .consultation, .tender: .opportunities
        case .venture, .hypothesis, .valueProposition, .experiment, .decision: .ventures
        case .research, .insight: .knowledge
        }
    }

    public var title: String {
        switch self {
        case .note: "Note"
        case .idea: "Idea"
        case .quotation: "Quotation"
        case .weblink: "Link"
        case .dossier: "Research Dossier"
        case .question: "Research Question"
        case .researchHypothesis: "Hypothesis"
        case .framework: "Theoretical Framework"
        case .methodology: "Methodology"
        case .finding: "Empirical Finding"
        case .counterargument: "Counterargument"
        case .caseStudy: "Case Study"
        case .source: "Source"
        case .annotation: "Annotation"
        case .author: "Author"
        case .theory: "Theory"
        case .concept: "Concept"
        case .organisation: "Organisation"
        case .industry: "Industry"
        case .process: "Business Process"
        case .market: "Market"
        case .regulation: "Regulation"
        case .technology: "Technology"
        case .claim: "Claim"
        case .manuscript: "Manuscript"
        case .publication: "Publication"
        case .newsletterEdition: "Newsletter Edition"
        case .convergencePoint: "Convergence Point"
        case .investmentThesis: "Investment Thesis"
        case .course: "Course"
        case .studyUnit: "Study Unit"
        case .certification: "Certification"
        case .competency: "Competency"
        case .objective: "Objective"
        case .project: "Project"
        case .action: "Action"
        case .opportunity: "Opportunity"
        case .challenge: "Industry Challenge"
        case .consultation: "Market Consultation"
        case .tender: "Tender"
        case .venture: "Venture"
        case .hypothesis: "Venture Hypothesis"
        case .valueProposition: "Value Proposition"
        case .experiment: "Experiment"
        case .decision: "Decision"
        case .research: "Market Research"
        case .insight: "Insight"
        }
    }

    public var pluralTitle: String {
        switch self {
        case .note: "Notes"
        case .quotation: "Quotations"
        case .weblink: "Links"
        case .dossier: "Dossiers"
        case .question: "Questions"
        case .researchHypothesis: "Hypotheses"
        case .framework: "Frameworks"
        case .methodology: "Methodologies"
        case .finding: "Findings"
        case .caseStudy: "Case Studies"
        case .investmentThesis: "Investment Theses"
        case .source: "Sources"
        case .theory: "Theories"
        case .industry: "Industries"
        case .process: "Processes"
        case .technology: "Technologies"
        case .studyUnit: "Study Units"
        case .opportunity: "Opportunities"
        case .research: "Market Research"
        case .competency: "Competencies"
        case .hypothesis: "Venture Hypotheses"
        default: title + "s"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .note: "tray"
        case .idea: "lightbulb"
        case .quotation: "quote.opening"
        case .weblink: "link"
        case .dossier: "books.vertical"
        case .question: "questionmark.circle"
        case .researchHypothesis: "h.circle"
        case .framework: "square.grid.3x3"
        case .methodology: "ruler"
        case .finding: "chart.dots.scatter"
        case .counterargument: "arrow.left.arrow.right"
        case .caseStudy: "building.columns"
        case .source: "doc.text"
        case .annotation: "highlighter"
        case .author: "person"
        case .theory: "atom"
        case .concept: "circle.hexagongrid"
        case .organisation: "building.2"
        case .industry: "gearshape.2"
        case .process: "arrow.triangle.branch"
        case .market: "chart.line.uptrend.xyaxis"
        case .regulation: "scale.3d"
        case .technology: "cpu"
        case .claim: "text.quote"
        case .manuscript: "doc.richtext"
        case .publication: "newspaper"
        case .newsletterEdition: "envelope.open"
        case .convergencePoint: "arrow.triangle.merge"
        case .investmentThesis: "chart.line.uptrend.xyaxis.circle"
        case .course: "graduationcap"
        case .studyUnit: "book"
        case .certification: "rosette"
        case .competency: "chart.bar"
        case .objective: "scope"
        case .project: "folder"
        case .action: "checkmark.circle"
        case .opportunity: "sparkles"
        case .challenge: "exclamationmark.triangle"
        case .consultation: "bubble.left.and.bubble.right"
        case .tender: "doc.text.magnifyingglass"
        case .venture: "paperplane"
        case .hypothesis: "questionmark.diamond"
        case .valueProposition: "gift"
        case .experiment: "flask"
        case .decision: "signpost.right"
        case .research: "magnifyingglass"
        case .insight: "brain"
        }
    }

    /// Workflow states. The first is the default; `doneStatuses` mark closed work.
    public var statuses: [String] {
        switch self {
        case .note, .idea, .quotation, .weblink, .research, .insight: ["Captured", "Developing", "Processed", "Archived"]
        case .dossier: ["Active", "Dormant", "Concluded", "Archived"]
        case .question: ["Open", "Investigating", "Answered", "Reframed"]
        case .researchHypothesis: ["Proposed", "Under investigation", "Supported", "Contested", "Refuted"]
        case .framework, .theory, .concept: ["Studying", "Understood", "Applied"]
        case .methodology: ["Considered", "Selected", "Rejected"]
        case .finding: ["Preliminary", "Established", "Disputed"]
        case .counterargument: ["Open", "Addressed", "Conceded"]
        case .caseStudy: ["Planned", "In progress", "Completed"]
        case .source: ["To read", "Reading", "Read", "Processed"]
        case .annotation: ["Noted", "Used"]
        case .author, .industry, .process, .market, .regulation, .technology: ["Noted", "Studied", "Central"]
        case .organisation: ["Noted", "Studied", "Central", "Prospect", "Contact", "Partner", "Client", "Competitor"]
        case .claim: ["Open", "Supported", "Contested", "Refuted"]
        case .manuscript: Workflow.statuses
        case .convergencePoint: ["Emerging", "Active", "Mature", "Dormant"]
        case .investmentThesis: ["Forming", "Testing", "Held", "Revised", "Abandoned"]
        case .publication: [Publications.awaiting, Publications.live, "Superseded", "Withdrawn"]
        case .newsletterEdition: ["Planning", "Drafting", "Ready", "Sent", "Cancelled"]
        case .course: ["Planned", "In progress", "Completed", "Dropped"]
        case .studyUnit: ["Planned", "Studying", "Completed"]
        case .certification: ["Planned", "Studying", "Scheduled", "Certified", "Expired"]
        case .competency: ["Novice", "Developing", "Proficient", "Expert"]
        case .objective: ["Active", "On hold", "Achieved", "Abandoned"]
        case .project: ["Planned", "Active", "On hold", "Completed", "Cancelled"]
        case .action: ["Next", "Waiting", "Someday", "Done"]
        case .opportunity: ["Identified", "Qualifying", "Pursuing", "Submitted", "Won", "Lost", "Declined"]
        case .challenge: ["Observed", "Investigating", "Addressed"]
        case .consultation: ["Open", "Responded", "Closed"]
        case .tender: ["Watching", "Bid / no-bid", "Preparing", "Submitted", "Awarded", "Lost", "No bid"]
        case .venture: ["Exploring", "Validating", "Building", "Paused", "Stopped"]
        case .hypothesis: ["Untested", "Testing", "Validated", "Invalidated"]
        case .valueProposition: ["Draft", "Testing", "Validated", "Retired"]
        case .experiment: ["Designed", "Running", "Concluded"]
        case .decision: ["Proposed", "Decided", "Reversed"]
        }
    }

    public var defaultStatus: String { statuses[0] }

    public var doneStatuses: Set<String> {
        if self == .manuscript { return [Workflow.published] }
        return Set(["Archived", "Processed", "Achieved", "Abandoned", "Completed", "Cancelled", "Done",
                    "Won", "Lost", "Declined", "Addressed", "Closed", "Awarded", "No bid", "Stopped",
                    "Validated", "Invalidated", "Retired", "Concluded", "Reversed", "Dropped", "Certified", "Expired",
                    "Answered", "Reframed", "Refuted", "Rejected", "Conceded", "Sent", "Withdrawn", "Superseded"])
            .intersection(statuses)
    }

    /// Where the record sits in the evidence model when nothing else is said.
    public var defaultEpistemic: Epistemic? {
        switch self {
        case .theory, .framework, .concept: .establishedTheory
        case .source, .annotation, .quotation: .sourceMaterial
        case .idea, .claim, .insight, .convergencePoint: .interpretation
        case .researchHypothesis, .hypothesis, .investmentThesis: .hypothesis
        case .finding: .evidence
        case .counterargument: .counterevidence
        case .question: .unresolved
        default: nil
        }
    }

    /// Kinds whose records weigh supporting and contradicting evidence.
    public var weighsEvidence: Bool {
        [.researchHypothesis, .claim, .question, .finding, .counterargument, .theory, .framework, .hypothesis,
         .investmentThesis, .convergencePoint].contains(self)
    }

    /// Kind-specific structured fields, stored as key/value text.
    public var fields: [FieldSpec] {
        switch self {
        case .quotation: [.init("speaker", "Said / written by"), .init("origin", "Where"), .init("locator", "Page / time")]
        case .weblink: [.init("url", "URL", .url)]
        case .dossier: [.init("question", "Primary research question", .longText), .init("scope", "Scope", .longText),
                        .init("discipline", "Disciplines")]
        case .question: [.init("type", "Type", .choice(["Primary", "Sub-question", "Open problem"]))]
        case .researchHypothesis: [.init("statement", "Formal statement", .longText),
                                   .init("prediction", "Observable prediction", .longText),
                                   .init("falsifier", "What would refute it", .longText)]
        case .framework, .theory: [.init("originator", "Originator"), .init("year", "Year"),
                                   .init("discipline", "Discipline"), .init("coreIdea", "Core proposition", .longText),
                                   .init("limitations", "Known limitations", .longText)]
        case .concept: [.init("definition", "Definition", .longText), .init("discipline", "Discipline")]
        case .methodology: [.init("design", "Design"), .init("data", "Data"), .init("limitations", "Limitations", .longText)]
        case .finding: [.init("method", "Method"), .init("sample", "Sample / context"),
                        .init("limitations", "Limitations", .longText)]
        case .counterargument: [.init("proponent", "Advanced by"), .init("response", "Response", .longText)]
        case .caseStudy: [.init("subject", "Subject"), .init("period", "Period"), .init("setting", "Setting")]
        case .source: SourceType.fieldSpecs
        case .annotation: [.init("locator", "Page / location"), .init("quote", "Quoted passage", .longText)]
        case .author: [.init("affiliation", "Affiliation"), .init("discipline", "Discipline"), .init("website", "Website", .url)]
        case .organisation: [.init("sector", "Sector"), .init("contact", "Key contact"),
                             .init("website", "Website", .url), .init("location", "Location")]
        case .industry, .market: [.init("scope", "Scope"), .init("characteristics", "Characteristics", .longText)]
        case .process: [.init("owner", "Typical owner"), .init("inputs", "Inputs / outputs")]
        case .regulation: [.init("jurisdiction", "Jurisdiction"), .init("instrument", "Instrument / reference"),
                           .init("inForce", "In force since"), .init("url", "URL", .url)]
        case .technology: [.init("maturity", "Maturity"), .init("capability", "Capability", .longText)]
        case .claim: [.init("scope", "Scope / conditions", .longText)]
        case .manuscript: [.init("subtitle", "Subtitle"), .init("abstract", "Abstract", .longText),
                           .init("slug", "Slug"), .init("collection", "Thematic collection"),
                           .init("keywords", "Keywords"), .init("byline", "Author byline"),
                           .init("targetWords", "Target length (words)")]
        case .convergencePoint: [.init("forces", "Converging forces", .longText), .init("horizon", "Time horizon"),
                                 .init("signals", "Leading signals", .longText),
                                 .init("implications", "Implications", .longText)]
        case .investmentThesis: [.init("thesis", "Thesis statement", .longText), .init("horizon", "Horizon"),
                                 .init("conviction", "Conviction", .choice(["Low", "Medium", "High"])),
                                 .init("catalysts", "Catalysts", .longText),
                                 .init("risks", "What would break it", .longText),
                                 .init("exposure", "Sectors / instruments")]
        case .publication: [.init("articleID", "Article ID"), .init("slug", "Slug"), .init("url", "Public URL", .url),
                            .init("revision", "Live revision"), .init("publishedAt", "Published"),
                            .init("receiptID", "Receipt"), .init("platform", "Platform"),
                            .init("demonstration", "Demonstration content", .choice(["no", "yes"]))]
        case .newsletterEdition: [.init("number", "Edition"), .init("sendDate", "Planned send date"),
                                  .init("subject", "Subject line"), .init("audience", "Audience"),
                                  .init("platform", "Platform")]
        case .course: [.init("provider", "Provider"), .init("code", "Course code"), .init("credits", "Credits / ECTS"),
                       .init("progress", "Progress %"), .init("url", "URL", .url)]
        case .studyUnit: [.init("chapter", "Chapter / module"), .init("pages", "Pages"), .init("exam", "Exam relevance")]
        case .certification: [.init("issuer", "Issuer"), .init("credentialID", "Credential ID"), .init("expires", "Expires")]
        case .competency: [.init("target", "Target level"), .init("evidence", "Evidence")]
        case .objective: [.init("horizon", "Horizon"), .init("measure", "Success measure")]
        case .project: [.init("outcome", "Outcome")]
        case .action: [.init("context", "Context"), .init("effort", "Effort")]
        case .opportunity: [.init("value", "Estimated value"), .init("source", "Source"),
                            .init("probability", "Probability %"), .init("url", "URL", .url)]
        case .challenge: [.init("industry", "Industry"), .init("impact", "Impact")]
        case .consultation: [.init("issuer", "Issuer"), .init("reference", "Reference"), .init("url", "URL", .url)]
        case .tender: [.init("buyer", "Contracting authority"), .init("reference", "Reference"),
                       .init("value", "Contract value"), .init("procedure", "Procedure"),
                       .init("cpv", "CPV codes"), .init("url", "URL", .url)]
        case .idea: [.init("trigger", "Trigger")]
        case .research: [.init("source", "Source"), .init("url", "URL", .url), .init("confidence", "Confidence")]
        case .insight: [.init("implication", "Implication")]
        case .venture: [.init("problem", "Problem"), .init("customer", "Target customer"), .init("model", "Business model")]
        case .hypothesis: [.init("belief", "We believe that…"), .init("evidence", "We'll know we're right when…"),
                           .init("risk", "Risk level")]
        case .valueProposition: [.init("customer", "Customer segment"), .init("job", "Job to be done"),
                                 .init("pain", "Pains relieved"), .init("gain", "Gains created")]
        case .experiment: [.init("method", "Method"), .init("metric", "Metric"),
                           .init("threshold", "Success threshold"), .init("result", "Result")]
        case .decision: [.init("options", "Options considered"), .init("rationale", "Rationale")]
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
            "exp": .experiment, "cert": .certification, "skill": .competency,
            "hyp": .researchHypothesis, "hypothesis": .researchHypothesis, "hypotheses": .researchHypothesis,
            "vhyp": .hypothesis, "venture hypothesis": .hypothesis,
            "q": .question, "rq": .question, "quote": .quotation, "link": .weblink, "url": .weblink,
            "ref": .source, "paper": .source, "book": .source, "article": .source, "reference": .source,
            "case": .caseStudy, "case study": .caseStudy, "counter": .counterargument, "method": .methodology,
            "unit": .studyUnit, "chapter": .studyUnit, "lecture": .studyUnit, "person": .author,
            "draft": .manuscript, "cp": .convergencePoint, "convergence": .convergencePoint,
            "thesis": .investmentThesis, "pub": .publication, "newsletter": .newsletterEdition, "edition": .newsletterEdition, "law": .regulation, "tech": .technology, "market research": .research,
        ]
        if let k = aliases[t] { self = k; return }
        guard let k = RecordKind.allCases.first(where: {
            $0.rawValue.lowercased() == t || $0.title.lowercased() == t || $0.pluralTitle.lowercased() == t
        }) else { return nil }
        self = k
    }
}

/// Publication workflow for manuscripts. `Approved` and `Published` can only be reached
/// through the approval and publishing commands, never by editing the status directly.
/// Statuses of a `publication` record, which mirrors an article on the public site.
public enum Publications {
    /// Sent, but Convergency has not yet confirmed that it stored this revision.
    public static let awaiting = "Awaiting confirmation"
    /// Convergency confirmed it stored this revision (a receipt with `persisted: true`).
    public static let live = "Live"
}

public enum Workflow {
    public static let draft = "Draft"
    public static let review = "Review"
    public static let approved = "Approved"
    public static let published = "Published"
    public static let revised = "Revised"
    public static let statuses = [draft, review, approved, published, revised]
    /// Statuses a person may set by hand.
    public static let manual: Set<String> = [draft, review, revised]
}

/// Where a statement sits between theory, evidence and opinion. Kept explicit so a reader
/// (or an agent) can always tell what is established, what is sourced and what is the author's own.
public enum Epistemic: String, CaseIterable, Codable, Sendable, Identifiable {
    case establishedTheory, sourceMaterial, interpretation, hypothesis, evidence, counterevidence, conclusion, unresolved

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .establishedTheory: "Established theory"
        case .sourceMaterial: "Source material"
        case .interpretation: "Personal interpretation"
        case .hypothesis: "Hypothesis"
        case .evidence: "Empirical evidence"
        case .counterevidence: "Counterevidence"
        case .conclusion: "Conclusion"
        case .unresolved: "Unresolved question"
        }
    }

    public var symbol: String {
        switch self {
        case .establishedTheory: "building.columns"
        case .sourceMaterial: "doc.text"
        case .interpretation: "person.crop.circle"
        case .hypothesis: "h.circle"
        case .evidence: "checkmark.seal"
        case .counterevidence: "xmark.seal"
        case .conclusion: "flag.checkered"
        case .unresolved: "questionmark.circle"
        }
    }
}

/// Types of library source. Stored in a source's `sourceType` field.
public enum SourceType: String, CaseIterable, Codable, Sendable, Identifiable {
    case paper, book, chapter, legislation, caseLaw, government, companyReport, website,
         lectureNotes, courseMaterial, correspondence, interview, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .paper: "Academic paper"
        case .book: "Book"
        case .chapter: "Book chapter"
        case .legislation: "Legislation"
        case .caseLaw: "Case law"
        case .government: "Government publication"
        case .companyReport: "Company report"
        case .website: "Website"
        case .lectureNotes: "Lecture notes"
        case .courseMaterial: "Course material"
        case .correspondence: "Correspondence"
        case .interview: "Interview"
        case .other: "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .paper: "doc.text"
        case .book, .chapter: "book.closed"
        case .legislation, .caseLaw: "scale.3d"
        case .government: "building.columns"
        case .companyReport: "chart.bar.doc.horizontal"
        case .website: "globe"
        case .lectureNotes: "pencil.and.list.clipboard"
        case .courseMaterial: "graduationcap"
        case .correspondence: "envelope"
        case .interview: "mic"
        case .other: "doc"
        }
    }

    public init?(loose text: String) {
        let t = text.lowercased().replacingOccurrences(of: " ", with: "")
        let aliases: [String: SourceType] = [
            "article": .paper, "journalarticle": .paper, "academicpaper": .paper, "inproceedings": .paper,
            "incollection": .chapter, "inbook": .chapter, "bookchapter": .chapter, "law": .legislation,
            "statute": .legislation, "case": .caseLaw, "judgment": .caseLaw, "report": .companyReport,
            "annualreport": .companyReport, "web": .website, "online": .website, "misc": .other,
            "techreport": .government, "governmentpublication": .government, "lecture": .lectureNotes,
            "course": .courseMaterial, "email": .correspondence, "letter": .correspondence,
        ]
        if let s = aliases[t] { self = s; return }
        guard let s = SourceType.allCases.first(where: {
            $0.rawValue.lowercased() == t || $0.title.lowercased().replacingOccurrences(of: " ", with: "") == t
        }) else { return nil }
        self = s
    }

    /// Library shelves shown in the sidebar.
    public enum Shelf: String, CaseIterable, Sendable, Identifiable {
        case papers, books, law, government, companyReports, websites, lectureNotes, courseMaterials, correspondence

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .papers: "Academic Papers"
            case .books: "Books"
            case .law: "Legislation & Case Law"
            case .government: "Government Publications"
            case .companyReports: "Company Reports"
            case .websites: "Websites"
            case .lectureNotes: "Lecture Notes"
            case .courseMaterials: "Course Materials"
            case .correspondence: "Correspondence & Interviews"
            }
        }
        public var types: [SourceType] {
            switch self {
            case .papers: [.paper]
            case .books: [.book, .chapter]
            case .law: [.legislation, .caseLaw]
            case .government: [.government]
            case .companyReports: [.companyReport]
            case .websites: [.website]
            case .lectureNotes: [.lectureNotes]
            case .courseMaterials: [.courseMaterial]
            case .correspondence: [.correspondence, .interview]
            }
        }
        public var symbol: String { types[0].symbol }
    }

    static let fieldSpecs: [FieldSpec] = [
        .init("sourceType", "Type", .choice(SourceType.allCases.map(\.rawValue))),
        .init("authors", "Authors (Family, Initials; …)"),
        .init("year", "Year"),
        .init("container", "Journal / publisher / issuer"),
        .init("volume", "Volume"), .init("issue", "Issue"), .init("pages", "Pages"),
        .init("doi", "DOI"), .init("isbn", "ISBN"), .init("url", "URL", .url),
        .init("accessed", "Accessed"),
        .init("citekey", "Citation key"),
        .init("provenance", "Provenance (where obtained, which version)", .longText),
    ]
}

public struct FieldSpec: Hashable, Sendable {
    public enum FieldType: Hashable, Sendable { case text, url, longText, choice([String]) }
    public let key: String
    public let label: String
    public let type: FieldType

    public init(_ key: String, _ label: String, _ type: FieldType = .text) {
        self.key = key
        self.label = label
        self.type = type
    }
}

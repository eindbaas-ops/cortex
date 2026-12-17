import CortexDomain
import Foundation

/// An illustrative research dossier used for demos, tests and first launch.
///
/// Everything is tagged `#fixture`. Hypotheses, findings and the draft are invented placeholders
/// that show the structure, not research results. The sources name well-known works by author,
/// year, title and venue only, and are left **unverified**: check each against the original
/// before citing it (the approval gate refuses unverified sources).
public enum ResearchFixtures {
    public static let tag = "fixture"
    public static let dossierID = "fixture-dossier-the-firm"
    public static let manuscriptID = "fixture-manuscript-the-firm"

    @discardableResult
    public static func load(into store: RecordStore) throws -> Record {
        try store.db.transaction {
            if let existing = try store.record(dossierID) { return existing }
            func add(_ r: Record) throws -> Record {
                var r = r
                r.tags.append(tag)
                r.origin = "fixture"
                return try store.save(r)
            }
            func link(_ a: Record, _ b: Record, _ rel: Relation, _ strength: EvidenceStrength? = nil,
                      locator: String = "", note: String = "") throws {
                try store.link(a.id, to: b.id, as: rel, strength: strength, locator: locator, note: note, origin: "fixture")
            }
            let caveat = "Fixture metadata for demonstration (author, year, title, venue only). Verify against the original publication before citing."

            let dossier = try add(Record(
                id: dossierID, kind: .dossier, title: "The Firm: AI, Outsourcing and the Economics of Coordination",
                body: """
                Working dossier on how AI changes the make-or-buy calculus.

                ## Scope
                Knowledge-intensive services: strategy and management consulting, legal and financial advisory, IT advisory.

                ## Approach
                Start from transaction cost economics and the knowledge-based view; test against agency, institutional and resource-dependence explanations.

                %% Fixture: replace with your own dossier via File ▸ Import. %%
                """,
                status: "Active",
                fields: ["question": "How does AI-mediated access to knowledge and execution alter make-or-buy decisions, the boundaries of firms and the economics of external consultancy?",
                         "discipline": "Institutional economics; organisation theory; strategy"],
                tags: ["theory-of-the-firm", "ai"], pinned: true))

            let rq = try add(Record(kind: .question,
                                    title: "How does AI-mediated access to knowledge and execution alter make-or-buy decisions, the boundaries of firms and the economics of external consultancy?",
                                    status: "Investigating", fields: ["type": "Primary"]))
            let sq1 = try add(Record(kind: .question, title: "Which advisory tasks are codifiable enough for AI to substitute external expertise?",
                                     fields: ["type": "Sub-question"]))
            let sq2 = try add(Record(kind: .question, title: "Does AI change the asset specificity of knowledge work, and with it the efficient governance form?",
                                     fields: ["type": "Sub-question"]))
            for q in [rq, sq1, sq2] { try link(q, dossier, .partOf) }

            let h1 = try add(Record(kind: .researchHypothesis,
                                    title: "H1 — AI lowers the cost of making advisory knowledge in-house more than the cost of buying it",
                                    body: "Illustrative hypothesis. If codified expertise becomes cheaply accessible inside the firm, the comparative advantage of external consultants in knowledge provision shrinks.",
                                    status: "Under investigation",
                                    fields: ["statement": "For codifiable advisory tasks, AI reduces internal production and coordination costs more than market transaction costs.",
                                             "prediction": "Declining share of external spend on codifiable advisory work in AI-adopting firms.",
                                             "falsifier": "External spend on codifiable advisory work stable or rising after AI adoption, controlling for firm size and sector."]))
            let h2 = try add(Record(kind: .researchHypothesis,
                                    title: "H2 — AI lowers market transaction costs, shifting work outward",
                                    body: "Illustrative rival hypothesis. AI also makes search, specification and monitoring of external providers cheaper, which favours buying.",
                                    status: "Proposed",
                                    fields: ["statement": "AI reduces search, contracting and monitoring costs for external services more than internal production costs.",
                                             "prediction": "More, smaller and more specialised external engagements."]))
            let h3 = try add(Record(kind: .researchHypothesis,
                                    title: "H3 — Consultancy value shifts from knowledge to legitimacy, accountability and implementation",
                                    body: "Illustrative hypothesis combining agency and institutional theory: when knowledge is abundant, firms buy what AI cannot supply.",
                                    status: "Proposed"))
            for h in [h1, h2, h3] { try link(h, dossier, .partOf); try link(h, rq, .answers) }

            // Frameworks, authors and seminal sources.
            struct Theory { let title, originator, year, idea, citekey, authors, work, venue: String; let type: SourceType }
            let theories: [Theory] = [
                .init(title: "Theory of the firm (Coase)", originator: "Ronald Coase", year: "1937",
                      idea: "Firms exist because using the price mechanism has costs; the boundary lies where the cost of organising internally equals the cost of using the market.",
                      citekey: "coase1937nature", authors: "Coase, R. H.", work: "The nature of the firm", venue: "Economica", type: .paper),
                .init(title: "Transaction cost economics", originator: "Oliver Williamson", year: "1985",
                      idea: "Governance form (market, hybrid, hierarchy) is chosen to economise on transaction costs, driven by asset specificity, uncertainty and frequency.",
                      citekey: "williamson1985economic", authors: "Williamson, O. E.", work: "The Economic Institutions of Capitalism", venue: "Free Press", type: .book),
                .init(title: "Bounded rationality", originator: "Herbert Simon", year: "1947",
                      idea: "Decision makers intend to be rational but are limited by information and cognitive capacity; organisations structure decisions to cope.",
                      citekey: "simon1947administrative", authors: "Simon, H. A.", work: "Administrative Behavior", venue: "Macmillan", type: .book),
                .init(title: "Knowledge-based theory of the firm", originator: "Robert Grant", year: "1996",
                      idea: "The firm's role is to integrate specialised knowledge held by individuals; coordination mechanisms determine its efficiency.",
                      citekey: "grant1996toward", authors: "Grant, R. M.", work: "Toward a knowledge-based theory of the firm", venue: "Strategic Management Journal", type: .paper),
                .init(title: "Organisational structures and coordination (Mintzberg)", originator: "Henry Mintzberg", year: "1979",
                      idea: "Organisations coordinate through mutual adjustment, direct supervision and standardisation of work, outputs, skills or norms.",
                      citekey: "mintzberg1979structuring", authors: "Mintzberg, H.", work: "The Structuring of Organizations", venue: "Prentice-Hall", type: .book),
                .init(title: "Agency theory", originator: "Michael Jensen & William Meckling", year: "1976",
                      idea: "Delegation creates agency costs (monitoring, bonding, residual loss) when principal and agent interests diverge.",
                      citekey: "jensen1976theory", authors: "Jensen, M. C.; Meckling, W. H.",
                      work: "Theory of the firm: Managerial behavior, agency costs and ownership structure", venue: "Journal of Financial Economics", type: .paper),
                .init(title: "Resource-based view", originator: "Jay Barney", year: "1991",
                      idea: "Sustained advantage comes from resources that are valuable, rare, inimitable and non-substitutable.",
                      citekey: "barney1991firm", authors: "Barney, J.", work: "Firm resources and sustained competitive advantage", venue: "Journal of Management", type: .paper),
                .init(title: "Institutional theory", originator: "Paul DiMaggio & Walter Powell", year: "1983",
                      idea: "Organisations in a field become similar through coercive, mimetic and normative pressures, seeking legitimacy as well as efficiency.",
                      citekey: "dimaggio1983iron", authors: "DiMaggio, P. J.; Powell, W. W.",
                      work: "The iron cage revisited: Institutional isomorphism and collective rationality in organizational fields", venue: "American Sociological Review", type: .paper),
                .init(title: "Resource dependence theory", originator: "Jeffrey Pfeffer & Gerald Salancik", year: "1978",
                      idea: "Organisations depend on external resources and act to manage that dependence and the power it gives others.",
                      citekey: "pfeffer1978external", authors: "Pfeffer, J.; Salancik, G. R.",
                      work: "The External Control of Organizations: A Resource Dependence Perspective", venue: "Harper & Row", type: .book),
                .init(title: "Organisational learning", originator: "Chris Argyris & Donald Schön", year: "1978",
                      idea: "Organisations learn by detecting and correcting error; single-loop learning adjusts actions, double-loop learning revises governing assumptions.",
                      citekey: "argyris1978organizational", authors: "Argyris, C.; Schön, D. A.",
                      work: "Organizational Learning: A Theory of Action Perspective", venue: "Addison-Wesley", type: .book),
                .init(title: "Service-dominant logic and co-creation", originator: "Stephen Vargo & Robert Lusch", year: "2004",
                      idea: "Value is co-created in use through the application of competences; goods are distribution mechanisms for service.",
                      citekey: "vargo2004evolving", authors: "Vargo, S. L.; Lusch, R. F.", work: "Evolving to a new dominant logic for marketing",
                      venue: "Journal of Marketing", type: .paper),
                .init(title: "Value chain (Porter)", originator: "Michael Porter", year: "1985",
                      idea: "A firm is a chain of primary and support activities; advantage arises from how activities are performed and linked.",
                      citekey: "porter1985competitive", authors: "Porter, M. E.", work: "Competitive Advantage: Creating and Sustaining Superior Performance",
                      venue: "Free Press", type: .book),
                .init(title: "Purchasing portfolio (Kraljic)", originator: "Peter Kraljic", year: "1983",
                      idea: "Classify purchases by profit impact and supply risk (leverage, strategic, bottleneck, non-critical) and manage each differently.",
                      citekey: "kraljic1983purchasing", authors: "Kraljic, P.", work: "Purchasing must become supply management",
                      venue: "Harvard Business Review", type: .paper),
            ]
            var theoryByKey: [String: Record] = [:]
            var sourceByKey: [String: Record] = [:]
            for t in theories {
                let theory = try add(Record(kind: .framework, title: t.title,
                                            fields: ["originator": t.originator, "year": t.year, "coreIdea": t.idea]))
                let source = try add(Record(kind: .source, title: t.work, status: "To read",
                                            fields: ["sourceType": t.type.rawValue, "authors": t.authors, "year": t.year,
                                                     "container": t.venue, "citekey": t.citekey, "provenance": caveat],
                                            verified: false))
                try link(theory, source, .derivesFrom)
                try link(theory, dossier, .appliesTo)
                for name in t.authors.split(separator: ";") {
                    let display = name.trimmingCharacters(in: .whitespaces)
                    let existing = try store.records(Filter(kinds: [.author], tag: tag)).first { $0.title == display }
                    let author = try existing ?? add(Record(kind: .author, title: display))
                    try link(source, author, .authoredBy)
                }
                theoryByKey[t.citekey] = theory
                sourceByKey[t.citekey] = source
            }
            try link(theoryByKey["williamson1985economic"]!, theoryByKey["coase1937nature"]!, .derivesFrom)
            try link(theoryByKey["williamson1985economic"]!, theoryByKey["simon1947administrative"]!, .derivesFrom)
            try link(theoryByKey["coase1937nature"]!, h1, .informs)
            try link(theoryByKey["williamson1985economic"]!, h1, .informs)
            try link(theoryByKey["grant1996toward"]!, h1, .informs)
            try link(theoryByKey["williamson1985economic"]!, h2, .informs)
            try link(theoryByKey["jensen1976theory"]!, h3, .informs)
            try link(theoryByKey["dimaggio1983iron"]!, h3, .informs)

            // Evidence: placeholders that show the model, explicitly unverified.
            let annotation = try add(Record(kind: .annotation, title: "Boundary of the firm at the margin",
                                            body: "Paraphrase, not a quotation: the firm expands until the cost of organising one more transaction internally equals the cost of carrying it out through the market.",
                                            fields: ["locator": "(add page after checking the original)"], verified: false))
            try link(annotation, sourceByKey["coase1937nature"]!, .annotates)
            try link(annotation, h1, .supports, .moderate, note: "Theoretical mechanism only; says nothing about AI. Provides the marginal comparison H1 relies on.")
            let finding = try add(Record(kind: .finding, title: "Illustrative finding: firms substitute junior advisory work with AI tools",
                                         body: "Placeholder for an empirical finding. Replace with a real study, survey or case and attach its source.",
                                         status: "Preliminary",
                                         fields: ["method": "(to be determined)", "limitations": "Invented placeholder; not evidence."],
                                         verified: false))
            try link(finding, h1, .supports, .weak, note: "Placeholder evidence for demonstration.")
            try link(finding, dossier, .partOf)
            let counter = try add(Record(kind: .counterargument,
                                         title: "Firm-specific context keeps asset specificity high, limiting AI substitution",
                                         body: "Advice that depends on tacit, firm-specific knowledge stays hard to codify; AI may then complement rather than replace consultants.",
                                         fields: ["proponent": "(interpretation, derived from transaction cost reasoning)"]))
            try link(counter, h1, .contradicts, .moderate, note: "Argument, not data: needs empirical support.")
            try link(counter, dossier, .partOf)
            let method = try add(Record(kind: .methodology, title: "Comparative case study of advisory procurement in AI-adopting firms",
                                        status: "Considered",
                                        fields: ["design": "Multiple-case, theory-testing", "data": "Interviews with procurement and strategy leads; spend data"]))
            try link(method, dossier, .partOf)
            let caseStudy = try add(Record(kind: .caseStudy, title: "Case A (anonymised): in-house strategy unit after AI adoption", status: "Planned"))
            try link(caseStudy, dossier, .partOf)
            try link(caseStudy, h1, .tests)

            // Atlas entities.
            let consulting = try add(Record(kind: .industry, title: "Management consulting"))
            let procurement = try add(Record(kind: .process, title: "Procurement of professional services"))
            let llm = try add(Record(kind: .technology, title: "Large language models",
                                     fields: ["capability": "Generation and retrieval of codified knowledge; drafting; analysis support."]))
            for e in [consulting, procurement, llm] { try link(e, dossier, .related) }
            try link(theoryByKey["kraljic1983purchasing"]!, procurement, .appliesTo)

            // Education: illustrative course and unit.
            let course = try add(Record(kind: .course, title: "Organisation and Strategy (illustrative course)",
                                        status: "In progress", fields: ["provider": "Open Universiteit (example)", "progress": "40"]))
            let unit = try add(Record(kind: .studyUnit, title: "Unit 3 — Transaction cost economics",
                                      body: "Notes from the study unit. Key idea: governance follows asset specificity, uncertainty and frequency.",
                                      status: "Studying",
                                      fields: ["chapter": "3"]))
            try link(unit, course, .partOf)
            try link(unit, theoryByKey["williamson1985economic"]!, .informs)

            // Manuscript.
            let manuscript = try add(Record(
                id: manuscriptID, kind: .manuscript, title: "Make, Buy or Prompt? AI and the Boundaries of the Firm",
                body: """
                ## Introduction

                Why do firms buy advice they could, in principle, produce themselves? Coase answered that using the market has costs [@coase1937nature], and transaction cost economics turned that answer into a theory of governance choice [@williamson1985economic]. This essay asks what happens to that choice when knowledge itself becomes cheap to access.

                %% Private note: tighten this paragraph once the case data are in. %%

                ## Two competing mechanisms

                AI can lower the cost of *making*: codified expertise becomes available inside the firm, and integrating specialised knowledge — the firm's core task in the knowledge-based view [@grant1996toward] — becomes easier. AI can equally lower the cost of *buying*: search, specification and monitoring of external providers become cheaper.

                | Mechanism | Predicted effect on consultancy spend |
                |---|---|
                | Lower internal knowledge costs | Falls for codifiable work |
                | Lower market transaction costs | Shifts to smaller, specialised engagements |

                ## What remains to be bought

                If knowledge provision commoditises, external advisers may still supply what AI cannot: accountability between principal and agent [@jensen1976theory] and legitimacy in an institutional field [@dimaggio1983iron].

                ## Next steps

                - Verify the sources in the library.
                - Replace the illustrative finding with real evidence.
                - Draft the case selection.
                """,
                fields: ["subtitle": "Illustrative draft from the example dossier",
                         "abstract": "An illustrative draft showing how CORTEX connects a research question, competing hypotheses and verified sources to a publishable manuscript.",
                         "slug": "make-buy-or-prompt", "collection": "The Firm", "keywords": "theory of the firm, transaction costs, AI",
                         "byline": "", "targetWords": "4000"]))
            try link(manuscript, dossier, .partOf)
            for key in ["coase1937nature", "williamson1985economic", "grant1996toward", "jensen1976theory", "dimaggio1983iron"] {
                try link(manuscript, sourceByKey[key]!, .cites)
            }
            return dossier
        }
    }

    /// Deletes every record tagged `#fixture` (their history is kept, so they can be restored).
    public static func remove(from store: RecordStore) throws -> Int {
        let ids = try store.records(RecordStore.Filter(tag: tag)).map(\.id)
        try store.db.transaction { for id in ids { try store.delete(id) } }
        return ids.count
    }
}

private typealias Filter = RecordStore.Filter

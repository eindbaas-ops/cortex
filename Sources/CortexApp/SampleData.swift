import CortexDomain
import Foundation

/// A small illustrative workspace, offered only on an empty database. Every record is tagged
/// #sample so it can be found and removed in one go.
@MainActor
enum SampleData {
    static func load(into model: AppModel) {
        let store = model.store
        let day: (Int) -> Date = { Calendar.current.date(byAdding: .day, value: $0, to: Date())! }
        model.perform {
            try store.db.transaction {
                func add(_ r: Record) throws -> Record {
                    var r = r
                    r.tags.append("sample")
                    return try store.save(r)
                }
                let objective = try add(Record(kind: .objective, title: "Launch a validated venture by Q4 2027",
                                               priority: 3, dueDate: day(320),
                                               fields: ["horizon": "12 months", "measure": "First paying customer"]))
                let learning = try add(Record(kind: .objective, title: "Build strategy & data competence",
                                              fields: ["measure": "Two certifications, one applied project"]))
                let venture = try add(Record(kind: .venture, title: "Inspection-as-a-Service",
                                             body: "Drone and sensor inspections sold as a subscription to asset owners.",
                                             status: "Validating",
                                             fields: ["problem": "Manual inspections are slow, costly and unsafe",
                                                      "customer": "Port authorities and infrastructure owners"],
                                             tags: ["infrastructure", "drones"]))
                let hypothesis = try add(Record(kind: .hypothesis, title: "Asset owners will pay per inspected km",
                                                status: "Testing", fields: ["belief": "Pricing per km is easier to budget",
                                                                            "evidence": "3 of 5 interviewees accept a quote"]))
                let experiment = try add(Record(kind: .experiment, title: "Five pricing interviews", status: "Running",
                                                dueDate: day(14), fields: ["metric": "Quotes accepted", "threshold": "≥ 3 of 5"]))
                let org = try add(Record(kind: .organisation, title: "Regional Port Authority", status: "Contact",
                                         fields: ["sector": "Maritime", "location": "Rotterdam"], tags: ["infrastructure"]))
                let tender = try add(Record(kind: .tender, title: "Framework contract: quay wall inspections",
                                            body: "Multi-year framework. Check consortium options and the CPV codes.",
                                            status: "Bid / no-bid", priority: 2, dueDate: day(21),
                                            fields: ["buyer": "Regional Port Authority", "procedure": "Open"],
                                            tags: ["infrastructure", "tender"]))
                let challenge = try add(Record(kind: .challenge, title: "Ageing quay walls need more frequent inspection",
                                               fields: ["industry": "Ports"]))
                let project = try add(Record(kind: .project, title: "Validate pricing model", status: "Active", dueDate: day(30)))
                let a1 = try add(Record(kind: .action, title: "Draft interview script", priority: 3, dueDate: day(2)))
                let a2 = try add(Record(kind: .action, title: "Decide bid / no-bid on quay wall tender", priority: 2, dueDate: day(10)))
                _ = try add(Record(kind: .action, title: "Book a call with the port's asset manager", priority: 1))
                let insight = try add(Record(kind: .insight, title: "Buyers budget per asset, not per hour",
                                             body: "Seen in two tenders and one interview. Implication: price per km.",
                                             fields: ["implication": "Price per km"]))
                let course = try add(Record(kind: .course, title: "Strategic Management", status: "In progress",
                                            fields: ["provider": "University", "credits": "6 ECTS", "progress": "40"]))
                let cert = try add(Record(kind: .certification, title: "Data analysis certificate", status: "Studying", dueDate: day(60)))
                _ = try add(Record(title: "Could the inspection data be sold to insurers?",
                                   body: "Thought during a podcast. Not sure where this belongs yet."))
                _ = try add(Record(kind: .idea, title: "Benchmark report as lead magnet"))

                try store.link(venture.id, to: objective.id, as: .supports)
                try store.link(hypothesis.id, to: venture.id, as: .partOf)
                try store.link(experiment.id, to: hypothesis.id, as: .validates)
                try store.link(project.id, to: objective.id, as: .supports)
                try store.link(a1.id, to: project.id, as: .partOf)
                try store.link(a2.id, to: tender.id, as: .partOf)
                try store.link(tender.id, to: org.id, as: .involves)
                try store.link(challenge.id, to: venture.id, as: .informs)
                try store.link(insight.id, to: hypothesis.id, as: .informs)
                try store.link(course.id, to: learning.id, as: .supports)
                try store.link(cert.id, to: learning.id, as: .supports)
            }
        }
    }
}

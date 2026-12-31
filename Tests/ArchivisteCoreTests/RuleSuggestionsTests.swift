import Foundation
import Testing
@testable import ArchivisteCore

@Test func folderMatcherHandlesInvalidPatternsAndUnicode() {
    let names = ["Rec\u{327}u.pdf", "Receipt.pdf", "Reçu.jpg"]
    let matches = Rule(filename: #"(?i)^reçu\.pdf$"#).nameMatcher
    #expect(names.filter(matches) == [names[0]])
    #expect(names.filter(Rule(filename: "  ").nameMatcher) == names)
    #expect(names.filter(Rule(filename: "(").nameMatcher).isEmpty)
}

@Test func `name options: every word first, then fewer, never a kind of file alone`() {
    let options = RuleSuggestions.nameOptions(for: "Facture_EDF_Electricite_10260541684 (1).pdf")
    #expect(options.map(\.cleanWords) == [["Facture EDF Electricite"], ["Facture EDF"], ["Facture"], ["Facture EDF Electricite"]])
    #expect(options.first?.extensions == ["pdf"] && options.last?.extensions == [])
    #expect(options.allSatisfy { $0.atStart })
    for option in options {
        #expect(Rule(filename: option.pattern).matchesName("Facture_EDF_Electricite_10260541684 (1).pdf"))
        #expect(NameMatch(pattern: option.pattern) == option, "\(option.pattern)")  // still editable as words
    }
    // Words split by numbers: the first ones, then fewer.
    let split = RuleSuggestions.nameOptions(for: "Releve 2026-03 compte joint.pdf").map(\.cleanWords)
    #expect(split.prefix(2) == [["Releve", "compte joint"], ["Releve"]])

    #expect(RuleSuggestions.nameOptions(for: "20260916.pdf").isEmpty)
    #expect(RuleSuggestions.nameOptions(for: "IMG_2041.HEIC").first?.kind == .image)
}

@MainActor @Test func pdfProgressIncludesUnreadableFiles() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let invoice = dir.appendingPathComponent("invoice.PDF")
    try MailImport.textPDF("Facture").write(to: invoice)
    let missing = dir.appendingPathComponent("missing.pdf")
    let other = dir.appendingPathComponent("notes.txt")
    var steps: [Int] = []
    let texts = await RuleSuggestions.quickTexts([invoice, other, missing]) { checked, total in
        #expect(total == 2)
        steps.append(checked)
    }
    #expect(steps == [0, 1, 2])
    #expect(texts.count == 1)
    #expect(texts[invoice]?.contains("Facture") == true)
}

@Test func `phrases: identifiers, then the lines on top, each found again in the text`() {
    let text = """
        OVH SAS          2 rue Kellermann
        59100 Roubaix
        SIRET : 424 761 419 00045    TVA : FR 22 424 761 419
        Facture n° FR12345678
        Date : 05/11/2026
        Total TTC        81,20 €
        Contact : support@ovh.com — www.ovhcloud.com
        Hébergement Web Pro
        """
    let phrases = RuleSuggestions.phrases(in: text)
    #expect(phrases.prefix(5) == ["424 761 419 00045", "FR 22 424 761 419", "ovh.com", "ovhcloud.com", "OVH SAS"])
    #expect(phrases.contains("2 rue Kellermann") && phrases.contains("Hébergement Web Pro"))
    // Labels, dates, amounts and references are left out.
    for left in ["Total TTC", "Date : 05/11/2026", "81,20 €", "Facture n° FR12345678", "59100 Roubaix"] {
        #expect(!phrases.contains(left), "\(left)")
    }
    // Every one makes a rule that takes this text.
    #expect(phrases.allSatisfy { Rule(contains: [$0]).matches(filename: "x.pdf", text: text) })
    #expect(RuleSuggestions.phrases(in: text, limit: 3).count == 3)
    #expect(RuleSuggestions.phrases(in: "12/03/2026\n81,20 €\nTotal").isEmpty)
    // Amounts and dates inside a line, labels and separators split off.
    let lines = RuleSuggestions.phrases(in: """
        Livraison Colissimo 1 9,90 €
        Fait à Rennes, le 18/06/2026
        Bailleur : SCI Les Ormes, 52 rue Saint-Hélier
        Agencement sur mesure · Menuiserie Kervella
        """)
    #expect(lines == ["SCI Les Ormes", "Fait à Rennes", "52 rue Saint-Hélier", "Agencement sur mesure", "Menuiserie Kervella"])
}

@Test func `phrases: amounts with no-break spaces, dates written out, "sa" the word`() {
    // French typography: a no-break space before "€" (a Word or HTML document keeps it).
    let spaced = RuleSuggestions.phrases(in: "Dupont Plomberie\nLivraison Colissimo 1 9,90\u{A0}€\nRemise fidélité 1\u{202F}234,56\u{202F}€")
    #expect(spaced == ["Dupont Plomberie"])
    let dated = RuleSuggestions.phrases(in: """
        Dupont Plomberie
        Facture du 5 novembre 2026
        Date de facturation 15 novembre 2026
        Facture de novembre 2026
        Invoice date November 5, 2026
        Cabinet Martin Mayer
        """)
    #expect(dated == ["Dupont Plomberie", "Cabinet Martin Mayer"])
    // A company's legal form in capitals only: "sa" is a word.
    let sa = RuleSuggestions.phrases(in: "Merci pour sa confiance\nDupont Plomberie SA\nLivré à sa demande")
    #expect(sa.first == "Dupont Plomberie SA")
}

@Test func `the rule that takes a file: its rank in the list, content rules only once read`() {
    let rules = [Rule(contains: ["OVH"]), Rule(filename: "(?i)^facture"), Rule(filename: "zzz", enabled: false)]
    let url = URL(fileURLWithPath: "/tmp/Facture 12.pdf")
    #expect(Rules.taker(rules, for: url, text: "OVH SAS")?.index == 1)  // name rules are tried first
    #expect(Rules.taker([rules[0]], for: url, text: "OVH SAS")?.index == 0)
    #expect(Rules.taker([rules[0]], for: url, text: nil) == nil)  // text not read: no content rule
    #expect(Rules.taker([rules[0], rules[2]], for: url, text: "EDF") == nil)
    // The name before Archiviste renamed it, given by the caller.
    let renamed = URL(fileURLWithPath: "/tmp/2026-11-05 - Facture OVH.pdf")
    #expect(Rules.taker([Rule(filename: "(?i)^invoice")], for: renamed, originalName: "Invoice-12.pdf", text: nil)?.index == 0)
}

@Test func `name options for the first file of its kind: fewer words stay, any kind goes when it takes no more`() {
    let options = RuleSuggestions.nameOptions(for: "Bulletin de paie Mars 2026.pdf",
                                              among: [["Bulletin de paie Mars 2026.pdf"], ["notes.txt"]])
    #expect(options.map(\.match.cleanWords) == [["Bulletin de paie Mars"], ["Bulletin de paie"], ["Bulletin de"], ["Bulletin"]])
    #expect(options.allSatisfy { $0.count == 1 && $0.match.extensions == ["pdf"] })
}

@Test func `name options counted on the folder, one per set of files`() {
    let names = [["Facture_EDF_123.pdf"], ["Facture_EDF_456.pdf"], ["2026-01-02 - Facture EDF.pdf", "Facture_EDF_9.png"],
                 ["Facture_Orange_1.pdf"]]
    let options = RuleSuggestions.nameOptions(for: "Facture_EDF_123.pdf", among: names)
    // "Facture EDF" PDF: 2 files; "Facture" PDF: 3; "Facture EDF" any kind: the png too (by its name of before).
    #expect(options.map(\.count) == [2, 3, 3])
    #expect(options.map(\.match.cleanWords) == [["Facture EDF"], ["Facture"], ["Facture EDF"]])
}

@Test func `phrase counts, and the first phrase checked is not one every file has`() {
    let texts = ["Hugo Lefèvre\nOVH SAS", "Hugo Lefèvre\nEDF", "Hugo Lefèvre\nOrange", "Hugo Lefèvre\nOVH SAS"]
    let counts = RuleSuggestions.counts(["Hugo Lefèvre", "OVH SAS"], in: texts)
    #expect(counts == ["Hugo Lefèvre": 4, "OVH SAS": 2])
    #expect(RuleSuggestions.preselected(["Hugo Lefèvre", "OVH SAS"], counts: counts, total: 4) == "OVH SAS")
    #expect(RuleSuggestions.preselected(["Hugo Lefèvre", "OVH SAS"], counts: counts, total: 3) == "Hugo Lefèvre")  // too few to tell
    #expect(RuleSuggestions.preselected(["Hugo Lefèvre"], counts: counts, total: 4) == "Hugo Lefèvre")
}

@Test func earlierPatternsStillMatchAfterManySuggestions() throws {
    let name = "Client0 Facture.pdf"
    let before = RuleSuggestions.nameOptions(for: name).map(\.pattern)
    let pattern = try #require(before.first)
    for i in 1...600 { _ = RuleSuggestions.nameOptions(for: "Client\(i) Facture.pdf") }
    #expect(RuleSuggestions.nameOptions(for: name).map(\.pattern) == before)
    #expect(Rule(filename: pattern).matchesName(name))
    #expect(!Rule(filename: pattern).matchesName("Client1 Facture.pdf"))
}

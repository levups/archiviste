import Foundation

/// Conditions to offer for a new rule drafted from one file: name patterns, from the most precise
/// to the broadest, and phrases picked from its text, each with how many files of its folder it
/// would take. The Folders page shows them next to the files of an inbox.
public enum RuleSuggestions {
    // MARK: Name

    /// A name condition, and how many files of the folder it takes.
    public struct NameOption: Sendable {
        public let match: NameMatch
        public let count: Int
    }

    /// Name conditions that take this file: every word of its name and its kind of file first,
    /// then fewer words (the first ones), then the same words for any kind of file. Never a kind
    /// of file alone: it would take every PDF of the folder. [] when the name has no word to
    /// look for ("20260916.pdf").
    public static func nameOptions(for filename: String) -> [NameMatch] {
        guard let base = Rule.draft(from: filename).nameMatch, !base.cleanWords.isEmpty else { return [] }
        let words = base.cleanWords
        var lists: [[String]] = (1...words.count).reversed().map { Array(words.prefix($0)) }
        // "Facture EDF" is one word of two parts: "Facture" alone is broader still.
        let parts = NameMatch.parts(words[0])
        if parts.count > 1 {
            lists += (1..<parts.count).reversed().map { [parts.prefix($0).joined(separator: " ")] }
        }
        var options = lists.map { NameMatch(words: $0, atStart: base.atStart, extensions: base.extensions) }
        if !base.extensions.isEmpty {
            options.append(NameMatch(words: words, atStart: base.atStart))
        }
        var seen = Set<String>()
        return options.filter { seen.insert($0.pattern).inserted && Rule(filename: $0.pattern).matchesName(filename) }
    }

    /// The same, each with the files of the folder it takes. `names`: for each file, the names a
    /// rule sees (now, and the one before Archiviste renamed it). The same words for any kind of
    /// file are left out when they take no more files here. Fewer words always stay, even taking
    /// the same files: they are for the files still to come (next month's "Bulletin de paie").
    public static func nameOptions(for filename: String, among names: [[String]]) -> [NameOption] {
        var taking: [[String]: [Int]] = [:]
        return nameOptions(for: filename).compactMap { match in
            let matches = Rule(filename: match.pattern).nameMatcher
            let taken = names.indices.filter { names[$0].contains(where: matches) }
            if match.extensions.isEmpty, taking[match.cleanWords] == taken { return nil }
            taking[match.cleanWords] = taking[match.cleanWords] ?? taken
            return NameOption(match: match, count: taken.count)
        }
    }

    // MARK: Content

    /// Labels and words found on any document, which tell nothing about where it comes from
    /// (words of two letters or more: shorter ones never count).
    static let common: Set<String> = [
        "facture", "invoice", "avoir", "devis", "recu", "receipt", "bon", "commande", "order", "total", "sous-total",
        "subtotal", "ttc", "ht", "tva", "vat", "tax", "taxe", "date", "page", "montant", "amount", "client", "customer",
        "reference", "ref", "no", "numero", "number", "description", "designation", "quantite", "qte", "qty",
        "prix", "price", "unitaire", "unit", "adresse", "address", "tel", "telephone", "phone", "email", "e-mail",
        "mail", "fax", "net", "payer", "due", "paid", "paye", "euros", "eur", "euro", "le", "la", "les",
        "de", "du", "des", "au", "aux", "et", "en", "the", "of", "to", "for", "and", "on", "in", "par", "pour", "sur",
        "votre", "vos", "your", "nous", "we", "merci", "thank", "you", "bonjour", "madame", "monsieur", "objet",
        "periode", "period", "echeance", "reglement", "payment", "paiement", "conditions", "mode", "remise",
        // Months: the date they are part of changes every time.
        "janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre",
        "decembre", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]

    /// A phrase's length, in characters: shorter ones are found anywhere, longer ones are sentences.
    static let lengths = 3...56
    /// Identifiers, and the capture group holding them: SIRET or SIREN, intra-EU VAT number,
    /// the domain of an email address or of a website.
    static let identifiers: [(Rx, Int)] = [
        (Rx(#"(?i)\b(?:siret|siren|rcs)\b[^\n\d]{0,24}(\d[\d ]{7,16}\d)"#), 1),
        (Rx(#"\b[A-Z]{2} ?\d{2} ?\d{3} ?\d{3} ?\d{3}\b"#), 0),
        // From the start of the address only: tried from every character of a long run with
        // no "@" (a token in a text file), the search would take quadratic time.
        (Rx(#"(?<![\w.+-])[\w.+-]+@((?:[\w-]+\.)+[A-Za-z]{2,})"#), 1),
        (Rx(#"(?i)(?:https?://|www\.)((?:[\w-]+\.)+[a-z]{2,})"#), 1),
    ]
    /// The legal forms that make a line a company name. Not `Naming.legalForm`: its short forms
    /// ("co", "ag", "sl") would take any line holding those letters as a word. "SA", "SAS" and
    /// "SpA" in capitals only: "sa", "sas" and "spa" are words ("merci pour sa confiance").
    static let company = Rx(#"\b(?:SA|SAS|SpA|SPA|(?i:SASU|SARL|EURL|SCI|SNC|Inc|Ltd|GmbH|LLC|BV))\b\.?"#)
    /// Columns of a layout (a run of spaces, a tab), separators ("·", "|", a dash),
    /// parts of an address ("…, 35000 Rennes"): each ends a phrase.
    static let columns = Rx(#"\t| {2,}| [·|–—] |, "#)
    /// "Bailleur : " before a value: the label says nothing of the issuer.
    static let label = Rx(#"^[^:]*: "#)
    /// An amount ("9,90 €", "€12.40", "81.20 EUR", "1 234,56 €" with no-break spaces, as a Word
    /// or HTML document keeps them): it changes every time, like a date.
    static let amount = Rx(#"(?i)\d[\d\p{Zs}.]*[,.]\d{2}\p{Zs}?(?:€|eur\b|usd\b|\$)|[€$]\p{Zs}?\d"#)

    /// Phrases from a document's text that would make a content condition: identifiers first (the
    /// issuer's SIRET or VAT number, the domain of its email or website), then its company name,
    /// then the lines from the top of the document, where the issuer usually is. Each one is a
    /// part of a line of the text as written, so that the rule finds it again: never across a line
    /// break. Dates, amounts, numbers and labels found on every document are left out.
    public static func phrases(in text: String, limit: Int = 12) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func add(_ phrase: String) {
            let p = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard out.count < limit, lengths.contains(p.count), seen.insert(fold(p)).inserted else { return }
            out.append(p)
        }
        for (re, group) in identifiers {
            for m in re.matches(text) { if let id = m.group(group, in: text) { add(group == 0 ? id : id.lowercased()) } }
        }
        let segments = text.components(separatedBy: .newlines)
            .flatMap { columns.split($0) }
            .map { label.sub($0, "").trimmingCharacters(in: .whitespaces) }
            .filter(isTelling)
        for s in segments where company.test(s) { add(s) }
        for s in segments { add(s) }
        return out
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// Mostly letters, with at least one word that is not a common label: a name, not a date,
    /// an amount, a reference or "Total TTC".
    static func isTelling(_ s: String) -> Bool {
        guard lengths.contains(s.count), !amount.test(s), !Candidates.dNum.test(s), !Candidates.dIso.test(s),
              !hasWrittenDate(s) else { return false }
        let letters = s.count(where: \.isLetter), digits = s.count(where: \.isNumber)
        guard letters >= 3, digits * 3 <= letters else { return false }
        return fold(s).components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "-")))
            .contains { !common.contains($0) && $0.count(where: \.isLetter) >= 2 }
    }

    /// A date written out, "5 novembre 2026" or "November 5, 2026", its month a real one.
    static func hasWrittenDate(_ s: String) -> Bool {
        Candidates.dTxt.matches(s).contains { $0.group(2, in: s).flatMap(Candidates.month) != nil }
            || Candidates.dTxtUS.matches(s).contains { $0.group(1, in: s).flatMap(Candidates.month) != nil }
    }

    /// How many of `texts` hold each phrase.
    public static func counts(_ phrases: [String], in texts: [String]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: phrases.map { phrase in
            let rule = Rule(contains: [phrase])
            return (phrase, texts.count { rule.missingPhrases(in: $0).isEmpty })
        })
    }

    /// The phrase to check first: the first one, unless most of the `total` files have it (the
    /// recipient's own name or address), then the first that tells this issuer from the others.
    /// With fewer than 4 files counted, there is nothing to tell: the first one.
    public static func preselected(_ phrases: [String], counts: [String: Int], total: Int) -> String? {
        guard total >= 4 else { return phrases.first }
        return phrases.first { Double(counts[$0] ?? 0) < Double(total) * 0.6 } ?? phrases.first
    }

    /// The text a folder's files are counted on: a PDF's own text layer, nil otherwise. No OCR,
    /// so that a whole folder can be swept in a moment; scans and other files are not counted.
    public static func quickText(_ url: URL) -> String? {
        url.pathExtension.lowercased() == "pdf" ? RuleText.pdfText(url) : nil
    }

    /// At most a few hundred PDFs, a few at a time: enough to tell a phrase found everywhere
    /// from a telling one.
    @concurrent public static func quickTexts(_ files: [URL],
        progress: @MainActor @Sendable (Int, Int) -> Void) async -> [URL: String] {
        let pdfs = Array(files.lazy.filter { $0.pathExtension.lowercased() == "pdf" }.prefix(300))
        await progress(0, pdfs.count)
        return await withTaskGroup(of: (URL, String?).self) { group in
            var next = pdfs.makeIterator(), out: [URL: String] = [:]
            // Unless cancelled: the sheet is closed, nothing more to read.
            for _ in 0..<6 { if let url = next.next() { _ = group.addTaskUnlessCancelled { (url, RuleSuggestions.quickText(url)) } } }
            var checked = 0
            for await (url, text) in group {
                guard !Task.isCancelled else { break }
                if let text { out[url] = text }
                checked += 1
                await progress(checked, pdfs.count)
                if let url = next.next() { _ = group.addTaskUnlessCancelled { (url, RuleSuggestions.quickText(url)) } }
            }
            return out
        }
    }
}

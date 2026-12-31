import ArchivisteCore
import SwiftUI

/// An inbox's files, each with the rule on the name that takes it, and for the one chosen, rules
/// to make from it: on its name (patterns from the most precise to the broadest) or on its content
/// (phrases read in it), each with how many files of the folder it would take.
struct FolderFilesSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let folder: UserConfig.Folder

    @State private var files: [Entry]?
    @State private var selection: URL?
    /// The rule on the name taking each file (those on the content need the text, read for the
    /// chosen file only), found again when the rules change.
    @State private var takers: [URL: (index: Int, rule: Rule)] = [:]
    /// The PDFs' text layers, read in the background to count the files a phrase finds; nil
    /// until read.
    @State private var texts: [URL: String]?
    @State private var needsTexts = false
    @State private var progress = (checked: 0, total: 0)

    /// A file, and the name it had before Archiviste renamed it (read once: it is in its mark).
    struct Entry: Sendable {
        let url: URL
        let originalName: String?
        /// Archiviste handled it in this folder: the app leaves it alone (`Marker.isMarked`).
        let handled: Bool
        /// The names a rule sees: now, and before.
        nonisolated var names: [String] { [url.lastPathComponent] + (originalName.map { [$0] } ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.down").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(folder.name).font(.headline)
                    Text("Choose a file: Archiviste suggests rules that take files like it.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 300)
                Divider()
                Group {
                    if let files, let entry = files.first(where: { $0.url == selection }) {
                        RuleDraftPanel(entry: entry, folder: folder, files: files, texts: texts,
                                       needsTexts: $needsTexts, progress: progress) { dismiss() }
                            .id(entry.url)
                    } else if files?.isEmpty == true {
                        // An inbox on a disk or a share not connected now lists as empty: say why instead.
                        if let volume = Volumes.missing(for: folder.url) {
                            ContentUnavailableView(String(localized: "Disk “\(volume)” not connected"), systemImage: "externaldrive.badge.xmark")
                        } else {
                            ContentUnavailableView("No files in this folder", systemImage: "tray")
                        }
                    } else if files == nil {
                        ProgressView()
                    } else {
                        Color.clear  // no file chosen: the list still keeps its place
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 880, height: 580)
        .task {
            let found = await Self.entries(AppModel.files(in: folder.url))
            files = found
            selection = found.first?.url
        }
        // A rule by name never needs the text of the other PDFs. Share one
        // sweep across selections once the user asks for content counts.
        .task(id: needsTexts) {
            guard needsTexts, let files, texts == nil else { return }
            let found = await RuleSuggestions.quickTexts(files.map(\.url)) { checked, total in
                progress = (checked, total)
            }
            if !Task.isCancelled { texts = found }
        }
        // Once the files are listed, and again when the rules change. Off the main actor: every
        // file against every rule, in a Downloads folder of thousands.
        .task(id: files == nil ? nil : model.rules) {
            guard let files else { return }
            let found = await Self.takers(model.rules, files)
            if !Task.isCancelled { takers = found }  // else the rules changed: the next run counts
        }
    }

    private var list: some View {
        List(files ?? [], id: \.url, selection: $selection) { entry in
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path))
                    .resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    if let (i, rule) = takers[entry.url] {
                        Text("Rule \(i + 1) · \(rule.label)")
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .help(entry.url.lastPathComponent)
        }
    }

    @concurrent private static func takers(_ rules: [Rule], _ files: [Entry]) async -> [URL: (index: Int, rule: Rule)] {
        var found: [URL: (index: Int, rule: Rule)] = [:]
        for entry in files {
            if Task.isCancelled { break }
            found[entry.url] = Rules.taker(rules, for: entry.url, originalName: entry.originalName, text: nil)
        }
        return found
    }

    /// Last arrived first: the files a rule is missing for are usually the new ones.
    @concurrent private static func entries(_ files: [URL]) async -> [Entry] {
        files.map { url in
            let original = Marker.originalName(url)
            return (Entry(url: url, originalName: original, handled: original != nil && Marker.isMarked(url)),
                    Files.arrived(url) ?? .distantPast)
        }
        .sorted { $0.1 > $1.1 }.map(\.0)
    }
}

private struct RuleDraftPanel: View {
    @Environment(AppModel.self) private var model
    let entry: FolderFilesSheet.Entry
    let folder: UserConfig.Folder
    let files: [FolderFilesSheet.Entry]
    let texts: [URL: String]?
    @Binding var needsTexts: Bool
    let progress: (checked: Int, total: Int)
    let done: () -> Void

    private enum Mode: Hashable { case name, content }
    @State private var mode = Mode.name
    @State private var options: [RuleSuggestions.NameOption] = []
    /// The name options are drafted: no "no word" message before.
    @State private var drafted = false
    @State private var choice = 0
    @State private var reading: RuleText.Reading?
    /// The rule taking it, content rules included once its text is read.
    @State private var taker: (index: Int, rule: Rule)?
    @State private var phrases: [String] = []
    /// The phrases are picked from the text: no "no phrase" message before, and the counts wait for them.
    @State private var phrasesRead = false
    @State private var chosen: Set<String> = []
    /// The user checked or unchecked a phrase: the counts coming later leave the choice alone.
    @State private var picked = false
    /// Per phrase, how many files of the folder have it, this one included; nil until counted.
    @State private var counts: [String: Int]?
    /// The same for the phrases checked together.
    @State private var checkedCount: Int?
    @State private var compared = 0

    private var url: URL { entry.url }
    private var ordered: [String] { phrases.filter(chosen.contains) }

    var body: some View {
        Form {
            Section {
                FileRow(name: url.lastPathComponent, detail: UserConfig.abbreviate(url.deletingLastPathComponent().path))
                status
            }
            Section {
                Picker("Rule", selection: $mode) {
                    Text("By name").tag(Mode.name)
                    Text("By content").tag(Mode.content)
                }
                .pickerStyle(.segmented).labelsHidden()
                switch mode {
                case .name: nameOptions
                case .content: contentOptions
                }
            }
            Section {
                HStack {
                    if let n = count { Text(matchesText(n)).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Create Rule from This File", action: create)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft == nil)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            let found = await Self.nameOptions(for: entry, among: files)
            guard !Task.isCancelled else { return }
            options = found
            drafted = true
            taker = Rules.taker(model.rules, for: url, originalName: entry.originalName, text: nil)
            let read = await RuleText.reading(url)
            guard !Task.isCancelled else { return }  // another file chosen: no phrases to look for
            reading = read
            taker = Rules.taker(model.rules, for: url, originalName: entry.originalName, text: read.text)
            phrases = await Self.phrases(in: read.text)
            chosen = phrases.first.map { [$0] } ?? []
            phrasesRead = true
        }
        .onChange(of: chosen) { Task { await countChecked() } }
        .onChange(of: model.rules) {  // changed meanwhile (rules.json edited): found again, as the list's are
            taker = Rules.taker(model.rules, for: url, originalName: entry.originalName, text: reading?.text)
        }
    }

    // MARK: Status

    /// The rule that takes it now, else what happens to it.
    @ViewBuilder private var status: some View {
        if let (i, rule) = taker {
            RuleLink(index: i, rule: rule) {
                // By id: the rules may have changed since it was found.
                model.selectedRuleID = model.rules.contains { $0.id == rule.id } ? rule.id : nil
                model.section = .rules
                done()
            }
        } else if reading != nil && !entry.handled {
            // As `process` goes: the model names PDFs and images not named "AAAA-MM-JJ - …" yet.
            NoRuleLabel(nameable: folder.usesModel && Config.isSupported(url) && !Naming.isNamed(url.lastPathComponent))
        }
        if entry.handled, let original = entry.originalName {
            Label(String(localized: "Already handled by Archiviste (was “\(original)”): the app leaves it alone, only the archiviste --force command takes it again"),
                  systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Name

    @concurrent private static func nameOptions(for entry: FolderFilesSheet.Entry, among files: [FolderFilesSheet.Entry]) async
        -> [RuleSuggestions.NameOption] {
        RuleSuggestions.nameOptions(for: entry.originalName ?? entry.url.lastPathComponent, among: files.map(\.names))
    }

    @ViewBuilder private var nameOptions: some View {
        if drafted && options.isEmpty {
            Text("No word in this name to look for: try the content.").foregroundStyle(.secondary)
        }
        ForEach(Array(options.enumerated()), id: \.offset) { i, option in
            Button { choice = i } label: {
                HStack(spacing: 8) {
                    Image(systemName: choice == i ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(choice == i ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    Text(RuleStyle.describe(option.match))
                    Spacer(minLength: 8)
                    Text(matchesText(option.count)).font(.subheadline).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(choice == i ? .isSelected : [])
        }
    }

    // MARK: Content

    @ViewBuilder private var contentOptions: some View {
        if let reading, phrasesRead {
            Label(RuleTest.describe(reading), systemImage: reading.text == nil ? "doc.questionmark" : "doc.text")
                .font(.subheadline).foregroundStyle(.secondary)
            if reading.text != nil && phrases.isEmpty {
                Text("No phrase stands out in this text.").foregroundStyle(.secondary)
            }
            if !phrases.isEmpty {
                comparisonStatus
                    .task(id: texts != nil) {
                        needsTexts = true
                        await recount()
                    }
                Text("The text contains all the phrases checked").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(phrases, id: \.self) { phrase in
                Toggle(isOn: Binding(get: { chosen.contains(phrase) }, set: {
                    picked = true
                    if $0 { chosen.insert(phrase) } else { chosen.remove(phrase) }
                })) {
                    HStack {
                        Text(phrase).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let n = counts?[phrase] {
                            Text(matchesText(n)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading \(url.lastPathComponent)").lineLimit(1).truncationMode(.middle)
            }
        }
    }

    private var comparisonStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            if texts == nil && progress.total > 0 {
                LabeledContent("PDFs checked") {
                    Text(verbatim: "\(progress.checked) / \(progress.total)")
                }
                ProgressView(value: Double(progress.checked), total: Double(progress.total))
            } else if counts == nil {
                ProgressView().controlSize(.small)
            } else {
                LabeledContent("Files compared") {
                    Text(verbatim: "\(compared) / \(files.count)")
                }
            }
        }
        .font(.subheadline)
        .monospacedDigit()
    }

    @concurrent private static func phrases(in text: String?) async -> [String] {
        text.map { RuleSuggestions.phrases(in: $0) } ?? []
    }

    /// The texts counted on: this file's, and the PDFs of the folder with a text layer (scans and
    /// other files are not read here). Include the selected file exactly once.
    private var counted: [String]? {
        guard let texts, let text = reading?.text else { return nil }
        return texts.compactMap { $0.key == url ? nil : $0.value } + [text]
    }

    /// Counts each phrase once both texts are there, then checks the telling one first.
    private func recount() async {
        guard let counted, !phrases.isEmpty, counts == nil else { return }
        let phrases = phrases
        let found = await Self.counts(phrases, in: counted)
        guard !Task.isCancelled else { return }
        compared = counted.count
        counts = found
        if !picked, let first = RuleSuggestions.preselected(phrases, counts: found, total: counted.count) {
            chosen = [first]
        }
        await countChecked()
    }

    private func countChecked() async {
        let ordered = ordered
        guard ordered.count > 1, let counted else { checkedCount = nil; return }
        checkedCount = nil  // not the count of the phrases checked before
        let n = await Self.count(all: ordered, in: counted)
        if ordered == self.ordered { checkedCount = n }  // else checked since: that change counts for itself
    }

    @concurrent private static func counts(_ phrases: [String], in texts: [String]) async -> [String: Int] {
        RuleSuggestions.counts(phrases, in: texts)
    }

    /// How many texts hold all these phrases.
    @concurrent private static func count(all phrases: [String], in texts: [String]) async -> Int {
        let rule = Rule(contains: phrases)
        return texts.count { rule.missingPhrases(in: $0).isEmpty }
    }

    // MARK: Rule

    private func matchesText(_ n: Int) -> String { String(localized: "Matches \(n) files here") }

    /// How many files here the rule as chosen matches. It goes after the others: some of those
    /// files may be taken first by an earlier rule, as the list says.
    private var count: Int? {
        switch mode {
        case .name: options.indices.contains(choice) ? options[choice].count : nil
        case .content: ordered.count == 1 ? counts?[ordered[0]] : checkedCount
        }
    }

    private var draft: Rule? {
        switch mode {
        case .name:
            guard options.indices.contains(choice) else { return nil }
            // Named after the words it looks for: a broad rule must not keep the name of one file.
            let match = options[choice].match
            return Rule(name: match.cleanWords.joined(separator: " "), filename: match.pattern)
        case .content:
            guard let first = ordered.first else { return nil }
            return Rule(name: first, contains: ordered)
        }
    }

    private func create() {
        guard let rule = draft else { return }
        model.addRule(rule, testing: url)
        done()
    }
}

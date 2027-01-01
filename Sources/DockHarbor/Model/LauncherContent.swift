import Foundation

/// One run of rows in the launcher, optionally under a heading.
struct LauncherSection: Equatable, Sendable {
    /// `nil` for an ungrouped run, which is what every list is while a search is running.
    var title: String?
    var entries: [CatalogEntry]
}

/// Turns a source's entries into the rows the launcher draws.
///
/// Pure, and tested as such: the grouping rule and the match ranking are the whole behaviour of the
/// list, and neither of them needs a window to be true.
enum LauncherContent {
    static func sections(
        source: AppsMenuSource, entries: [CatalogEntry], query: String, now: Date = Date()
    ) -> [LauncherSection] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty else {
            // A search is already a filter; grouping its handful of results by category would put
            // more headings on screen than answers.
            let matches = matches(in: entries, query: trimmed)
            return matches.isEmpty ? [] : [LauncherSection(title: nil, entries: matches)]
        }

        // Favourites are in bar order and Recents are in recency order; both orders are the point of
        // the list, and grouping would destroy them.
        guard source == .allApps else {
            return entries.isEmpty ? [] : [LauncherSection(title: nil, entries: entries)]
        }

        let grouped = Dictionary(grouping: entries, by: \.category)
        let categories = grouped.keys.sorted().map { category in
            let members = grouped[category, default: []]
            // Applications are sorted by name; the system sections arrive in an order that was
            // chosen — the Finder's sidebar order for the folders, and Sleep before Shut Down for
            // the power rows, so the destructive one is not next to the harmless one.
            return LauncherSection(
                title: category.title,
                entries: category.isSystem
                    ? members
                    : members.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }

        let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
        let recent = entries.compactMap { entry -> (entry: CatalogEntry, date: Date)? in
            guard case .launch = entry.action, let date = entry.installedAt,
                  date >= cutoff, date <= now else { return nil }
            return (entry, date)
        }.sorted {
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.entry.name.localizedStandardCompare($1.entry.name) == .orderedAscending
        }.map(\.entry)
        guard !recent.isEmpty else { return categories }
        let heading = String(localized: "Recently Installed", comment: "Launcher heading for apps installed in the past week")
        return [LauncherSection(title: heading, entries: recent)] + categories
    }

    // MARK: - Search

    private struct SearchKey: Sendable {
        let folded: String
        let words: [String]
        let wordInitials: String
        let compactPinyin: String?
        let pinyinInitials: String?
    }

    private final class SearchKeyCache: @unchecked Sendable {
        static let shared = SearchKeyCache()
        private let lock = NSLock()
        private var keys: [String: SearchKey] = [:]

        func key(for name: String) -> SearchKey {
            lock.lock()
            if let existing = keys[name] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            let computed = Self.build(name)
            lock.lock()
            if keys.count >= 2048 { keys.removeAll(keepingCapacity: true) }
            keys[name] = computed
            lock.unlock()
            return computed
        }

        func preheat(names: [String]) {
            var missing: [String] = []
            lock.lock()
            for name in names where keys[name] == nil {
                missing.append(name)
            }
            lock.unlock()
            guard !missing.isEmpty else { return }
            let built = missing.map { ($0, Self.build($0)) }
            lock.lock()
            if keys.count + built.count > 2048 { keys.removeAll(keepingCapacity: true) }
            for (name, key) in built { keys[name] = key }
            lock.unlock()
        }

        private static func build(_ name: String) -> SearchKey {
            let folded = LauncherContent.fold(name)
            let words = folded.split(whereSeparator: { " -_.".contains($0) }).map(String.init)
            let wordInitials = words.count > 1 ? String(words.compactMap(\.first)) : ""
            let latin = LauncherContent.fold(name.applyingTransform(.toLatin, reverse: false) ?? name)
            if latin != folded {
                let tokens = latin.split { !$0.isLetter && !$0.isNumber }
                return SearchKey(
                    folded: folded,
                    words: words,
                    wordInitials: wordInitials,
                    compactPinyin: tokens.joined(),
                    pinyinInitials: String(tokens.compactMap(\.first)))
            }
            return SearchKey(
                folded: folded,
                words: words,
                wordInitials: wordInitials,
                compactPinyin: nil,
                pinyinInitials: nil)
        }
    }

    /// Pre-computes folded and pinyin search keys off the main thread so the first search keystroke
    /// does not pay ICU's one-time `Han-Latin` table load cost on the UI thread.
    @discardableResult
    static func preheatSearchIndex(
        for entries: [CatalogEntry], systemNames: [String]? = nil
    ) -> Task<Void, Never> {
        let extraNames = systemNames ?? (
            SystemCatalog.settingsPanes().map(\.name)
            + SystemCatalog.folders().map(\.name)
            + SystemCatalog.power().map(\.name)
        )
        let names = entries.map(\.name) + extraNames
        return Task.detached(priority: .utility) {
            SearchKeyCache.shared.preheat(names: names)
        }
    }

    /// Best matches first: what you typed starting the name, then starting a word inside it, then
    /// its initials, then anywhere at all. "code" should reach Visual Studio Code before Xcode.
    static func matches(in entries: [CatalogEntry], query: String) -> [CatalogEntry] {
        let needle = fold(query)
        guard !needle.isEmpty else { return entries }
        let compactQuery = needle.filter { $0.isLetter || $0.isNumber }

        // Two statements, not one chain: as a single expression it is more than Swift 6.4's type
        // checker will solve in time.
        let ranked: [(rank: Int, index: Int, entry: CatalogEntry)] = entries
            .enumerated()
            .compactMap { index, entry in
                score(entry.name, needle: needle, compactQuery: compactQuery)
                    .map { (rank: $0, index: index, entry: entry) }
            }
        // `sorted` is not stable, so the original index breaks ties rather than leaving the
        // order of equally good matches to the sort's internals.
        return ranked
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }
            .map(\.entry)
    }

    private static func score(_ name: String, needle: String, compactQuery: String) -> Int? {
        let key = SearchKeyCache.shared.key(for: name)
        if key.folded.hasPrefix(needle) { return 0 }
        if key.words.contains(where: { $0.hasPrefix(needle) }) { return 1 }
        if !key.wordInitials.isEmpty, key.wordInitials.hasPrefix(needle) { return 2 }
        if key.folded.contains(needle) { return 3 }
        guard !compactQuery.isEmpty,
              let compact = key.compactPinyin,
              let initials = key.pinyinInitials else { return nil }
        if compact.hasPrefix(compactQuery) || initials.hasPrefix(compactQuery) { return 4 }
        if compact.contains(compactQuery) { return 5 }
        return nil
    }

    /// Case and accents both have to go: nobody types the é in Café.
    private static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
}

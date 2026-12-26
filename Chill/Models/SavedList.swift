import Foundation

/// Reads a saved list one entry at a time, so a single unreadable entry cannot
/// hide the rest.
enum SavedList<Item: Decodable> {
    private struct Entry: Decodable {
        let item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    static func decode(_ data: Data) -> (items: [Item], complete: Bool) {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return ([], false) }
        let items = entries.compactMap(\.item)
        return (items, items.count == entries.count)
    }

    /// Keeps a copy of data it cannot fully read, because the next save
    /// replaces the original.
    static func load(from defaults: UserDefaults, key: String) -> [Item] {
        guard let data = defaults.data(forKey: key) else { return [] }
        let result = decode(data)
        if !result.complete { defaults.set(data, forKey: key + ".unreadable") }
        return result.items
    }
}

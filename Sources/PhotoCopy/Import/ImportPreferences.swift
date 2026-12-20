import Foundation
import CryptoKit
import PhotoCore

struct ImportPreferences {
    private let store = UserDefaults.standard

    var destination: URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let legacy = pictures.appendingPathComponent(AppLanguage.ru.text("appTitle"), isDirectory: true)
        let defaultFolder = FileManager.default.fileExists(atPath: legacy.path)
            ? legacy : pictures.appendingPathComponent("PhotoCopy", isDirectory: true)
        return store.url(forKey: "targetFolder") ?? defaultFolder
    }

    var videos: Bool { store.object(forKey: "includeMovies") as? Bool ?? true }

    func saveDestination(_ folder: URL) {
        store.set(folder, forKey: "targetFolder")
    }

    func saveVideoPreference(_ enabled: Bool) {
        store.set(enabled, forKey: "includeMovies")
    }

    func collectionKey(for identity: String) -> String {
        SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func selectedMonths(for collection: String) -> Set<Int> {
        months(forKey: "months-" + collection)
    }

    func lastBatch(for collection: String) -> Set<Int> {
        months(forKey: "last-" + collection)
    }

    func saveSelection(_ months: Set<Int>, for collection: String) {
        store.set(months.sorted(), forKey: "months-" + collection)
    }

    func saveBatch(_ months: Set<Int>, for collection: String) {
        store.set(months.sorted(), forKey: "last-" + collection)
    }

    private func months(forKey key: String) -> Set<Int> {
        Set(store.array(forKey: key) as? [Int] ?? [])
    }
}

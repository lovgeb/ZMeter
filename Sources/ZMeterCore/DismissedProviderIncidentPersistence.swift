import Foundation

public enum DismissedProviderIncidentPersistence {
    public static let defaultsKey = "dismissedProviderIncidents.v1"

    public static func load(from defaults: UserDefaults = .standard) -> [String: DismissedProviderIncident] {
        guard let data = defaults.data(forKey: defaultsKey), let decoded = try? JSONDecoder().decode(
            [String: DismissedProviderIncident].self,
            from: data
        ) else { return [:] }
        return sanitize(decoded)
    }

    public static func save(
        _ dismissed: [String: DismissedProviderIncident],
        to defaults: UserDefaults = .standard
    ) {
        let cleaned = sanitize(dismissed)
        guard !cleaned.isEmpty else {
            defaults.removeObject(forKey: defaultsKey)
            return
        }
        guard let data = try? JSONEncoder().encode(cleaned) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    public static func clear(from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    private static func sanitize(
        _ raw: [String: DismissedProviderIncident]
    ) -> [String: DismissedProviderIncident] {
        var cleaned: [String: DismissedProviderIncident] = [:]
        for rawKey in raw.keys.sorted() {
            guard let incident = raw[rawKey], incident.severity.isIncident else { continue }
            let key = QuotaParser.canonicalKey(for: rawKey)
            guard !key.isEmpty else { continue }
            cleaned[key] = incident
        }
        return cleaned
    }
}

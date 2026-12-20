import Foundation

public enum AppLanguage: String, CaseIterable {
    case en, ru, es, tr

    private static let preference = "interfaceLanguage"

    public static var current: Self {
        if let saved = UserDefaults.standard.string(forKey: preference),
           let language = Self(rawValue: saved) {
            return language
        }
        return Locale.preferredLanguages.lazy
            .compactMap { Locale(identifier: $0).language.languageCode?.identifier }
            .compactMap(Self.init(rawValue:)).first ?? .en
    }

    public var name: String {
        switch self {
        case .en: return "English"
        case .ru: return "Русский"
        case .es: return "Español"
        case .tr: return "Türkçe"
        }
    }

    public var locale: Locale { Locale(identifier: rawValue) }

    public func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.preference)
    }

    private static let tables: [Self: Bundle] = {
        let directory = Bundle.main.resourceURL?.appendingPathComponent("PhotoCopy_PhotoCore.bundle")
        let installedBundle = directory.flatMap(Bundle.init(url:))
        #if PHOTOCOPY_APP
        guard let resources = installedBundle else { return [:] }
        #else
        let resources = installedBundle ?? .module
        #endif
        return Dictionary(uniqueKeysWithValues: Self.allCases.compactMap { language in
            guard let url = resources.url(forResource: language.rawValue, withExtension: "lproj"),
                  let bundle = Bundle(url: url) else { return nil }
            return (language, bundle)
        })
    }()

    public func text(_ key: String) -> String {
        Self.tables[self]?.localizedString(forKey: key, value: nil, table: nil) ?? key
    }

    public func month(_ month: Int) -> String {
        guard (1...12).contains(month) else { return text("undated") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.standaloneMonthSymbols[month - 1].capitalized(with: locale)
    }
}

public func tr(_ key: String, _ arguments: any CustomStringConvertible...) -> String {
    let language = AppLanguage.current
    let value = language.text(key)
    guard !arguments.isEmpty else { return value }
    let values: [CVarArg] = arguments.map {
        if let number = $0 as? Int {
            return number.formatted(.number.locale(language.locale)) as NSString
        }
        return $0.description as NSString
    }
    return String(format: value, locale: language.locale, arguments: values)
}

import Foundation

public struct TinyASRModelPack: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let shortCode: String
    public let displayName: String
    public let languagesDescription: String
    public let remoteFileName: String
    public let sizeMB: Double
    public let isRecommended: Bool
    public let excludedLanguages: [String]

    public init(
        id: String,
        shortCode: String,
        displayName: String,
        languagesDescription: String,
        remoteFileName: String,
        sizeMB: Double,
        isRecommended: Bool = false,
        excludedLanguages: [String] = []
    ) {
        self.id = id
        self.shortCode = shortCode
        self.displayName = displayName
        self.languagesDescription = languagesDescription
        self.remoteFileName = remoteFileName
        self.sizeMB = sizeMB
        self.isRecommended = isRecommended
        self.excludedLanguages = excludedLanguages
    }

    public var downloadURL: URL {
        URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/\(remoteFileName)")!
    }
}

public enum ModelCatalog {
    public static let defaultModelID = "en-ru-uk"
    public static let globallyExcludedLanguages: Set<String> = ["uk"]

    public static let allPacks: [TinyASRModelPack] = [
        TinyASRModelPack(
            id: "en-ru-uk",
            shortCode: "RU · EN",
            displayName: "Русский · English",
            languagesDescription: "Русский и английский (рекомендуется)",
            remoteFileName: "en-ru-uk.tzf.gz",
            sizeMB: 33.4,
            isRecommended: true,
            excludedLanguages: ["uk"]
        ),
        TinyASRModelPack(
            id: "en-es-it-pt",
            shortCode: "EN · ES · IT · PT",
            displayName: "English · Español · Italiano · Português",
            languagesDescription: "Английский и романские языки",
            remoteFileName: "en-es-it-pt.tzf.gz",
            sizeMB: 32.2
        ),
        TinyASRModelPack(
            id: "fr-de",
            shortCode: "FR · DE",
            displayName: "Français · Deutsch",
            languagesDescription: "Французский и немецкий",
            remoteFileName: "fr-de.tzf.gz",
            sizeMB: 32.3
        ),
        TinyASRModelPack(
            id: "pl-cs-sk",
            shortCode: "PL · CS · SK",
            displayName: "Polski · Čeština · Slovenčina",
            languagesDescription: "Польский, чешский, словацкий",
            remoteFileName: "pl-cs-sk.tzf.gz",
            sizeMB: 31.8
        ),
        TinyASRModelPack(
            id: "bg-sr-hr-bs-sl-mk",
            shortCode: "BG · SR · HR · SL",
            displayName: "Български · Srpski · Hrvatski · Bosanski · Slovenščina · Македонски",
            languagesDescription: "Южнославянские языки",
            remoteFileName: "bg-sr-hr-bs-sl-mk.tzf.gz",
            sizeMB: 36.8
        ),
        TinyASRModelPack(
            id: "nl-sv-no-da-is-af",
            shortCode: "NL · SV · NO · DA",
            displayName: "Nederlands · Svenska · Norsk · Dansk · Íslenska · Afrikaans",
            languagesDescription: "Германские и скандинавские языки",
            remoteFileName: "nl-sv-no-da-is-af.tzf.gz",
            sizeMB: 38.3
        ),
        TinyASRModelPack(
            id: "kk-ky",
            shortCode: "KK · KY",
            displayName: "Қазақша · Кыргызча",
            languagesDescription: "Казахский и кыргызский",
            remoteFileName: "kk-ky.tzf.gz",
            sizeMB: 37.8
        ),
        TinyASRModelPack(
            id: "tr-az",
            shortCode: "TR · AZ",
            displayName: "Türkçe · Azərbaycan",
            languagesDescription: "Турецкий и азербайджанский",
            remoteFileName: "tr-az.tzf.gz",
            sizeMB: 31.3
        ),
        TinyASRModelPack(
            id: "uz",
            shortCode: "UZ",
            displayName: "Oʻzbekcha",
            languagesDescription: "Узбекский",
            remoteFileName: "uz.tzf.gz",
            sizeMB: 34.2
        ),
        TinyASRModelPack(
            id: "ar",
            shortCode: "AR",
            displayName: "العربية",
            languagesDescription: "Арабский",
            remoteFileName: "ar.tzf.gz",
            sizeMB: 31.3
        ),
        TinyASRModelPack(
            id: "he",
            shortCode: "HE",
            displayName: "עברית",
            languagesDescription: "Иврит",
            remoteFileName: "he.tzf.gz",
            sizeMB: 37.8
        ),
        TinyASRModelPack(
            id: "hi-mr-ur",
            shortCode: "HI · MR · UR",
            displayName: "हिन्दी · मराठी · اردو",
            languagesDescription: "Хинди, маратхи, урду",
            remoteFileName: "hi-mr-ur.tzf.gz",
            sizeMB: 31.8
        ),
        TinyASRModelPack(
            id: "id-ms",
            shortCode: "ID · MS",
            displayName: "Bahasa Indonesia · Melayu",
            languagesDescription: "Индонезийский и малайский",
            remoteFileName: "id-ms.tzf.gz",
            sizeMB: 31.3
        ),
        TinyASRModelPack(
            id: "ja",
            shortCode: "JA",
            displayName: "日本語",
            languagesDescription: "Японский",
            remoteFileName: "ja.tzf.gz",
            sizeMB: 38.8
        ),
        TinyASRModelPack(
            id: "ko",
            shortCode: "KO",
            displayName: "한국어",
            languagesDescription: "Корейский",
            remoteFileName: "ko.tzf.gz",
            sizeMB: 37.8
        ),
        TinyASRModelPack(
            id: "vi",
            shortCode: "VI",
            displayName: "Tiếng Việt",
            languagesDescription: "Вьетнамский",
            remoteFileName: "vi.tzf.gz",
            sizeMB: 36.8
        ),
        TinyASRModelPack(
            id: "zh",
            shortCode: "ZH",
            displayName: "中文",
            languagesDescription: "Китайский",
            remoteFileName: "zh.tzf.gz",
            sizeMB: 37.2
        ),
        TinyASRModelPack(
            id: "en-fa",
            shortCode: "EN · FA",
            displayName: "English · فارسی",
            languagesDescription: "Английский и персидский",
            remoteFileName: "en-fa.tzf.gz",
            sizeMB: 30.1
        ),
        TinyASRModelPack(
            id: "en-km",
            shortCode: "EN · KM",
            displayName: "English · ខ្មែរ",
            languagesDescription: "Английский и кхмерский",
            remoteFileName: "en-km.tzf.gz",
            sizeMB: 30.1
        )
    ]

    public static func pack(for id: String) -> TinyASRModelPack? {
        allPacks.first(where: { $0.id == id })
    }
}

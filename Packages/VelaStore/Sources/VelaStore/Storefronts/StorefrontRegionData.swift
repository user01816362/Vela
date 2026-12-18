import Foundation

public struct StorefrontRegion: Identifiable, Sendable, Codable, Hashable {
    public var id: String { code }
    public let code: String
    public let englishName: String
    public let localizedName: String
    public let flagEmoji: String
    public let currencyCode: String
    public let searchAliases: [String]

    public init(
        code: String,
        englishName: String,
        localizedName: String,
        flagEmoji: String,
        currencyCode: String,
        searchAliases: [String] = []
    ) {
        self.code = code.uppercased()
        self.englishName = englishName
        self.localizedName = localizedName
        self.flagEmoji = flagEmoji
        self.currencyCode = currencyCode.uppercased()
        self.searchAliases = searchAliases
    }
}

enum StorefrontRegionData {
    private struct Seed: Sendable {
        let code: String
        let english: String
        let localized: String
        let currency: String
        let aliases: [String]

        init(_ code: String, _ english: String, _ localized: String, _ currency: String, _ aliases: [String] = []) {
            self.code = code
            self.english = english
            self.localized = localized
            self.currency = currency
            self.aliases = aliases
        }
    }

    static let allRegions: [StorefrontRegion] = seeds.map { seed in
        StorefrontRegion(
            code: seed.code,
            englishName: seed.english,
            localizedName: seed.localized,
            flagEmoji: StorefrontCatalog.flagEmoji(forCountryCode: seed.code),
            currencyCode: seed.currency,
            searchAliases: seed.aliases
        )
    }

    // 177 Apple App Store storefronts (ISO-2, English, native/localized, currency, Arabic/common aliases).
    private static let seeds: [Seed] = [
        Seed("AF", "Afghanistan", "افغانستان", "USD"),
        Seed("AL", "Albania", "Shqipëri", "USD"),
        Seed("DZ", "Algeria", "الجزائر", "USD", ["Algérie"]),
        Seed("AO", "Angola", "Angola", "USD"),
        Seed("AI", "Anguilla", "Anguilla", "USD"),
        Seed("AG", "Antigua and Barbuda", "Antigua and Barbuda", "USD"),
        Seed("AR", "Argentina", "Argentina", "USD", ["الأرجنتين"]),
        Seed("AM", "Armenia", "Հայաստան", "USD"),
        Seed("AU", "Australia", "Australia", "AUD", ["أستراليا"]),
        Seed("AT", "Austria", "Österreich", "EUR", ["النمسا"]),
        Seed("AZ", "Azerbaijan", "Azərbaycan", "USD"),
        Seed("BS", "Bahamas", "Bahamas", "USD"),
        Seed("BH", "Bahrain", "البحرين", "USD"),
        Seed("BD", "Bangladesh", "বাংলাদেশ", "USD"),
        Seed("BB", "Barbados", "Barbados", "USD"),
        Seed("BY", "Belarus", "Беларусь", "USD"),
        Seed("BE", "Belgium", "België", "EUR", ["Belgique", "بلجيكا"]),
        Seed("BZ", "Belize", "Belize", "USD"),
        Seed("BJ", "Benin", "Bénin", "USD"),
        Seed("BM", "Bermuda", "Bermuda", "USD"),
        Seed("BT", "Bhutan", "འབྲུག", "USD"),
        Seed("BO", "Bolivia", "Bolivia", "USD"),
        Seed("BA", "Bosnia and Herzegovina", "Bosna i Hercegovina", "EUR"),
        Seed("BW", "Botswana", "Botswana", "USD"),
        Seed("BR", "Brazil", "Brasil", "BRL", ["البرازيل"]),
        Seed("VG", "British Virgin Islands", "British Virgin Islands", "USD"),
        Seed("BN", "Brunei", "Brunei Darussalam", "USD"),
        Seed("BG", "Bulgaria", "България", "BGN"),
        Seed("BF", "Burkina Faso", "Burkina Faso", "USD"),
        Seed("KH", "Cambodia", "កម្ពុជា", "USD"),
        Seed("CM", "Cameroon", "Cameroun", "USD"),
        Seed("CA", "Canada", "Canada", "CAD", ["كندا"]),
        Seed("CV", "Cape Verde", "Cabo Verde", "USD"),
        Seed("KY", "Cayman Islands", "Cayman Islands", "USD"),
        Seed("TD", "Chad", "Tchad", "USD", ["تشاد"]),
        Seed("CL", "Chile", "Chile", "CLP"),
        Seed("CN", "China mainland", "中国大陆", "CNY", ["الصين", "China"]),
        Seed("CO", "Colombia", "Colombia", "COP"),
        Seed("CG", "Congo, Republic of the", "Congo-Brazzaville", "USD"),
        Seed("CD", "Congo, Democratic Republic of the", "Congo-Kinshasa", "USD"),
        Seed("CR", "Costa Rica", "Costa Rica", "USD"),
        Seed("CI", "Côte d’Ivoire", "Côte d’Ivoire", "USD", ["Ivory Coast"]),
        Seed("HR", "Croatia", "Hrvatska", "EUR"),
        Seed("CY", "Cyprus", "Κύπρος", "EUR"),
        Seed("CZ", "Czechia", "Česko", "CZK", ["Czech Republic"]),
        Seed("DK", "Denmark", "Danmark", "DKK", ["الدنمارك"]),
        Seed("DM", "Dominica", "Dominica", "USD"),
        Seed("DO", "Dominican Republic", "República Dominicana", "USD"),
        Seed("EC", "Ecuador", "Ecuador", "USD"),
        Seed("EG", "Egypt", "مصر", "EGP"),
        Seed("SV", "El Salvador", "El Salvador", "USD"),
        Seed("EE", "Estonia", "Eesti", "EUR"),
        Seed("SZ", "Eswatini", "Eswatini", "USD"),
        Seed("ET", "Ethiopia", "ኢትዮጵያ", "USD"),
        Seed("FJ", "Fiji", "Fiji", "USD"),
        Seed("FI", "Finland", "Suomi", "EUR", ["فنلندا"]),
        Seed("FR", "France", "France", "EUR", ["فرنسا"]),
        Seed("GA", "Gabon", "Gabon", "USD"),
        Seed("GM", "Gambia", "Gambia", "USD"),
        Seed("GE", "Georgia", "საქართველო", "USD"),
        Seed("DE", "Germany", "Deutschland", "EUR", ["ألمانيا"]),
        Seed("GH", "Ghana", "Ghana", "USD"),
        Seed("GR", "Greece", "Ελλάδα", "EUR", ["اليونان"]),
        Seed("GD", "Grenada", "Grenada", "USD"),
        Seed("GT", "Guatemala", "Guatemala", "USD"),
        Seed("GW", "Guinea-Bissau", "Guiné-Bissau", "USD"),
        Seed("GY", "Guyana", "Guyana", "USD"),
        Seed("HN", "Honduras", "Honduras", "USD"),
        Seed("HK", "Hong Kong", "香港", "HKD", ["هونغ كونغ"]),
        Seed("HU", "Hungary", "Magyarország", "HUF"),
        Seed("IS", "Iceland", "Ísland", "USD"),
        Seed("IN", "India", "भारत", "INR", ["الهند"]),
        Seed("ID", "Indonesia", "Indonesia", "IDR", ["إندونيسيا"]),
        Seed("IQ", "Iraq", "العراق", "USD"),
        Seed("IE", "Ireland", "Éire", "EUR", ["أيرلندا"]),
        Seed("IL", "Israel", "ישראל", "ILS"),
        Seed("IT", "Italy", "Italia", "EUR", ["إيطاليا"]),
        Seed("JM", "Jamaica", "Jamaica", "USD"),
        Seed("JP", "Japan", "日本", "JPY", ["اليابان"]),
        Seed("JO", "Jordan", "الأردن", "USD"),
        Seed("KZ", "Kazakhstan", "Қазақстан", "KZT"),
        Seed("KE", "Kenya", "Kenya", "USD"),
        Seed("KR", "Korea, Republic of", "대한민국", "KRW", ["South Korea", "كوريا الجنوبية"]),
        Seed("XK", "Kosovo", "Kosovë", "EUR"),
        Seed("KW", "Kuwait", "الكويت", "USD"),
        Seed("KG", "Kyrgyzstan", "Кыргызстан", "USD"),
        Seed("LA", "Laos", "ລາວ", "USD"),
        Seed("LV", "Latvia", "Latvija", "EUR"),
        Seed("LB", "Lebanon", "لبنان", "USD"),
        Seed("LR", "Liberia", "Liberia", "USD"),
        Seed("LY", "Libya", "ليبيا", "USD"),
        Seed("LT", "Lithuania", "Lietuva", "EUR"),
        Seed("LU", "Luxembourg", "Lëtzebuerg", "EUR"),
        Seed("MO", "Macao", "澳門", "USD"),
        Seed("MG", "Madagascar", "Madagasikara", "USD"),
        Seed("MW", "Malawi", "Malawi", "USD"),
        Seed("MY", "Malaysia", "Malaysia", "MYR", ["ماليزيا"]),
        Seed("MV", "Maldives", "ދިވެހިރާއްޖެ", "USD"),
        Seed("ML", "Mali", "Mali", "USD"),
        Seed("MT", "Malta", "Malta", "EUR"),
        Seed("MR", "Mauritania", "موريتانيا", "USD"),
        Seed("MU", "Mauritius", "Mauritius", "USD"),
        Seed("MX", "Mexico", "México", "MXN", ["المكسيك"]),
        Seed("FM", "Micronesia", "Micronesia", "USD"),
        Seed("MD", "Moldova", "Moldova", "USD"),
        Seed("MN", "Mongolia", "Монгол", "USD"),
        Seed("ME", "Montenegro", "Crna Gora", "EUR"),
        Seed("MS", "Montserrat", "Montserrat", "USD"),
        Seed("MA", "Morocco", "المغرب", "MAD", ["Maroc"]),
        Seed("MZ", "Mozambique", "Moçambique", "USD"),
        Seed("MM", "Myanmar", "မြန်မာ", "USD"),
        Seed("NA", "Namibia", "Namibia", "USD"),
        Seed("NR", "Nauru", "Nauru", "USD"),
        Seed("NP", "Nepal", "नेपाल", "USD"),
        Seed("NL", "Netherlands", "Nederland", "EUR", ["هولندا"]),
        Seed("NZ", "New Zealand", "Aotearoa", "NZD", ["نيوزيلندا"]),
        Seed("NI", "Nicaragua", "Nicaragua", "USD"),
        Seed("NE", "Niger", "Niger", "USD"),
        Seed("NG", "Nigeria", "Nigeria", "NGN"),
        Seed("MK", "North Macedonia", "Северна Македонија", "USD"),
        Seed("NO", "Norway", "Norge", "NOK", ["النرويج"]),
        Seed("OM", "Oman", "عُمان", "USD", ["عمان"]),
        Seed("PK", "Pakistan", "پاکستان", "PKR", ["باكستان"]),
        Seed("PW", "Palau", "Palau", "USD"),
        Seed("PA", "Panama", "Panamá", "USD"),
        Seed("PG", "Papua New Guinea", "Papua New Guinea", "USD"),
        Seed("PY", "Paraguay", "Paraguay", "USD"),
        Seed("PE", "Peru", "Perú", "PEN"),
        Seed("PH", "Philippines", "Pilipinas", "PHP", ["الفلبين"]),
        Seed("PL", "Poland", "Polska", "PLN", ["بولندا"]),
        Seed("PT", "Portugal", "Portugal", "EUR", ["البرتغال"]),
        Seed("QA", "Qatar", "قطر", "QAR"),
        Seed("RO", "Romania", "România", "RON"),
        Seed("RU", "Russia", "Россия", "RUB", ["روسيا"]),
        Seed("RW", "Rwanda", "Rwanda", "USD"),
        Seed("KN", "St. Kitts and Nevis", "St. Kitts and Nevis", "USD"),
        Seed("LC", "St. Lucia", "St. Lucia", "USD"),
        Seed("VC", "St. Vincent and the Grenadines", "St. Vincent and the Grenadines", "USD"),
        Seed("ST", "São Tomé and Príncipe", "São Tomé e Príncipe", "USD"),
        Seed("SA", "Saudi Arabia", "المملكة العربية السعودية", "SAR", ["السعودية", "KSA"]),
        Seed("SN", "Senegal", "Sénégal", "USD"),
        Seed("RS", "Serbia", "Србија", "EUR"),
        Seed("SC", "Seychelles", "Seychelles", "USD"),
        Seed("SL", "Sierra Leone", "Sierra Leone", "USD"),
        Seed("SG", "Singapore", "Singapore", "SGD", ["سنغافورة"]),
        Seed("SK", "Slovakia", "Slovensko", "EUR"),
        Seed("SI", "Slovenia", "Slovenija", "EUR"),
        Seed("SB", "Solomon Islands", "Solomon Islands", "USD"),
        Seed("ZA", "South Africa", "South Africa", "ZAR", ["جنوب أفريقيا"]),
        Seed("ES", "Spain", "España", "EUR", ["إسبانيا"]),
        Seed("LK", "Sri Lanka", "ශ්‍රී ලංකාව", "USD"),
        Seed("SR", "Suriname", "Suriname", "USD"),
        Seed("SE", "Sweden", "Sverige", "SEK", ["السويد"]),
        Seed("CH", "Switzerland", "Schweiz", "CHF", ["Suisse", "سويسرا"]),
        Seed("TW", "Taiwan", "台灣", "TWD", ["تايوان"]),
        Seed("TJ", "Tajikistan", "Тоҷикистон", "USD"),
        Seed("TZ", "Tanzania", "Tanzania", "TZS"),
        Seed("TH", "Thailand", "ประเทศไทย", "THB", ["تايلاند"]),
        Seed("TO", "Tonga", "Tonga", "USD"),
        Seed("TT", "Trinidad and Tobago", "Trinidad and Tobago", "USD"),
        Seed("TN", "Tunisia", "تونس", "USD"),
        Seed("TR", "Türkiye", "Türkiye", "TRY", ["Turkey", "تركيا"]),
        Seed("TM", "Turkmenistan", "Türkmenistan", "USD"),
        Seed("TC", "Turks and Caicos Islands", "Turks and Caicos Islands", "USD"),
        Seed("UG", "Uganda", "Uganda", "USD"),
        Seed("UA", "Ukraine", "Україна", "USD", ["أوكرانيا"]),
        Seed("AE", "United Arab Emirates", "الإمارات العربية المتحدة", "AED", ["الإمارات", "UAE"]),
        Seed("GB", "United Kingdom", "United Kingdom", "GBP", ["UK", "بريطانيا", "المملكة المتحدة"]),
        Seed("US", "United States", "United States", "USD", ["USA", "أمريكا", "الولايات المتحدة"]),
        Seed("UY", "Uruguay", "Uruguay", "USD"),
        Seed("UZ", "Uzbekistan", "Oʻzbekiston", "USD"),
        Seed("VU", "Vanuatu", "Vanuatu", "USD"),
        Seed("VE", "Venezuela", "Venezuela", "USD"),
        Seed("VN", "Vietnam", "Việt Nam", "VND", ["فيتنام"]),
        Seed("YE", "Yemen", "اليمن", "USD"),
        Seed("ZM", "Zambia", "Zambia", "USD"),
        Seed("ZW", "Zimbabwe", "Zimbabwe", "USD"),
    ]
}

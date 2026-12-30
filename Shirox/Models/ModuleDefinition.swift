import Foundation

struct ModuleDefinition: Codable, Identifiable, Equatable {
    var id: String { scriptUrl }
    let sourceName: String
    let iconUrl: String?
    let author: ModuleAuthor?
    let version: String
    let baseUrl: String?               // absent in Luna manga manifests
    let searchBaseUrl: String?
    let scriptUrl: String
    let type: String
    let asyncJS: Bool?
    let streamType: String?
    let quality: String?
    let language: String?
    let softsub: Bool?
    let supportsLocalPlayback: Bool?   // true only for the special local-files module
    let supportsJellyfin: Bool?        // true only for the special Jellyfin module
    var jsonUrl: String?     // stored client-side; not present in module JSON
    var scriptContent: String? // cached script content
    var iconData: String?      // cached icon data (Base64)
    /// Set for a Seanime provider installed from its manifest.
    var seanime: SeanimeProviderInfo?
    /// Installed from files on the device rather than a link: there's nothing to update it from.
    var fromFile: Bool?
    /// Its script was changed in the app. Updates leave it alone until it's reverted.
    var scriptEdited: Bool?
    /// Set for a Stremio addon, or a Nuvio, Vega, SkyStream or Mana provider.
    var ext: ExtensionInfo?

    var isFromFile: Bool { fromFile == true }
    var isScriptEdited: Bool { scriptEdited == true }

    var isLocalPlayback: Bool { supportsLocalPlayback == true }
    var isJellyfin: Bool { supportsJellyfin == true }
    var isManga: Bool { type == "mangas" || type == "manga" }
    /// Gives a chapter's text (`extractText`) rather than its pages.
    var isNovel: Bool { type == "novels" || type == "novel" }
    /// Read rather than watched.
    var hasChapters: Bool { isManga || isNovel }

    /// The source site's page for a title, from the `href` this module gave it — for opening in a
    /// browser. Relative paths (`/anime/1`, `anime/1`) resolve against `baseUrl`; bare ids
    /// (Seanime providers, some modules) aren't web pages and give nil, as do local-file and
    /// Jellyfin modules.
    func webURL(forHref href: String) -> URL? {
        guard !isLocalPlayback, !isJellyfin else { return nil }
        return Self.webURL(forHref: href, baseUrl: baseUrl)
    }

    /// `webURL(forHref:)` without a module record — e.g. one since removed. Only absolute
    /// hrefs resolve when `baseUrl` is nil.
    static func webURL(forHref href: String, baseUrl: String?) -> URL? {
        let href = href.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL?
        if href.hasPrefix("//") {
            url = URL(string: "https:" + href)
        } else if let absolute = URL(string: href), absolute.scheme != nil {
            url = absolute
        } else if href.contains("/") {
            let path = href.hasPrefix("/") ? href : "/" + href
            url = baseUrl.flatMap { URL(string: $0) }.flatMap { URL(string: path, relativeTo: $0)?.absoluteURL }
        } else {
            url = nil
        }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    private enum CodingKeys: String, CodingKey {
        case sourceName, iconUrl, author, version, baseUrl, searchBaseUrl,
             scriptUrl, type, asyncJS, streamType, quality, language, softsub,
             supportsLocalPlayback, supportsJellyfin, jsonUrl, scriptContent, iconData, seanime,
             fromFile, scriptEdited, ext
    }

    /// Luna-style manifests capitalize URL ("iconURL"/"scriptURL") and omit baseUrl.
    /// Decoding accepts both spellings; encoding stays canonical (CodingKeys above)
    /// so modules already persisted by ModuleManager keep round-tripping.
    private enum LunaKeys: String, CodingKey {
        case iconURL, scriptURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let luna = try decoder.container(keyedBy: LunaKeys.self)
        sourceName = try c.decode(String.self, forKey: .sourceName)
        iconUrl = try c.decodeIfPresent(String.self, forKey: .iconUrl)
            ?? luna.decodeIfPresent(String.self, forKey: .iconURL)
        author = try c.decodeIfPresent(ModuleAuthor.self, forKey: .author)
        version = try c.decode(String.self, forKey: .version)
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        searchBaseUrl = try c.decodeIfPresent(String.self, forKey: .searchBaseUrl)
        if let s = try c.decodeIfPresent(String.self, forKey: .scriptUrl) {
            scriptUrl = s
        } else {
            scriptUrl = try luna.decode(String.self, forKey: .scriptURL)
        }
        type = try c.decode(String.self, forKey: .type)
        asyncJS = try c.decodeIfPresent(Bool.self, forKey: .asyncJS)
        streamType = try c.decodeIfPresent(String.self, forKey: .streamType)
        quality = try c.decodeIfPresent(String.self, forKey: .quality)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        softsub = try c.decodeIfPresent(Bool.self, forKey: .softsub)
        supportsLocalPlayback = try c.decodeIfPresent(Bool.self, forKey: .supportsLocalPlayback)
        supportsJellyfin = try c.decodeIfPresent(Bool.self, forKey: .supportsJellyfin)
        jsonUrl = try c.decodeIfPresent(String.self, forKey: .jsonUrl)
        scriptContent = try c.decodeIfPresent(String.self, forKey: .scriptContent)
        iconData = try c.decodeIfPresent(String.self, forKey: .iconData)
        seanime = try c.decodeIfPresent(SeanimeProviderInfo.self, forKey: .seanime)
        fromFile = try c.decodeIfPresent(Bool.self, forKey: .fromFile)
        scriptEdited = try c.decodeIfPresent(Bool.self, forKey: .scriptEdited)
        ext = try c.decodeIfPresent(ExtensionInfo.self, forKey: .ext)
    }
}

struct ModuleAuthor: Codable, Equatable {
    let name: String
    let icon: String?

    private enum CodingKeys: String, CodingKey { case name, icon }
    private enum LunaKeys: String, CodingKey { case iconURL }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let luna = try decoder.container(keyedBy: LunaKeys.self)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
            ?? luna.decodeIfPresent(String.self, forKey: .iconURL)
    }
}

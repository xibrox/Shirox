import XCTest
@testable import Shirox

final class NovelTests: XCTestCase {
    // MARK: What modules return

    func testChaptersComeFromAJSONStringOldestFirst() throws {
        // A Sora-style function returns JSON in a string, encoded once more by the bridge.
        let list = #"[{"href":"n/2","title":"Chapter 2.5: It&#39;s Late","number":2.5},{"href":"n/1","title":"Prologue","number":1},{"href":"n/1","title":"Prologue"},{"href":"n","title":"Error"}]"#
        let json = try XCTUnwrap(String(bytes: JSONEncoder().encode(list), encoding: .utf8))
        let object = try XCTUnwrap(JSEngine.moduleObject(json) as? [[String: Any]])
        let chapters = JSEngine.parseNovelChapters(object, novelHref: "n")
        XCTAssertEqual(chapters.map(\.href), ["n/1", "n/2"])
        XCTAssertEqual(chapters.map(\.number), [1, 2.5])
        XCTAssertEqual(chapters[1].displayName, "Chapter 2.5: It's Late")
        XCTAssertEqual(chapters[1].label, "2.5")
    }

    func testChapterWithoutANumberTakesItFromItsTitle() {
        let chapters = JSEngine.parseNovelChapters([["href": "a", "title": "Vol 1 Chapter 7 - Rain"], ["href": "b", "title": "Afterword"]], novelHref: "n")
        XCTAssertEqual(chapters.map(\.number), [7, 2])
    }

    func testMangaObjectsStillParse() throws {
        let object = try JSEngine.moduleObject(#"{"en":[["1",[{"id":"c1","chapter":1}]]]}"#)
        XCTAssertEqual(JSEngine.parseMangaChapters(object).map(\.href), ["c1"])
    }

    func testFailuresAreNotShownAsText() {
        XCTAssertEqual(JSEngine.novelText(fromModule: #"{"text":"Error extracting text"}"#), "")
        XCTAssertEqual(JSEngine.novelText(fromModule: "<p>Error extracting text</p>"), "")
        XCTAssertEqual(JSEngine.novelText(fromModule: "undefined"), "")
        XCTAssertEqual(JSEngine.novelText(fromModule: #"{"text":"<p>Hi</p>"}"#), "<p>Hi</p>")
        XCTAssertEqual(JSEngine.novelText(fromModule: "<p>Hi</p>"), "<p>Hi</p>")
    }

    func testAScriptIsRecognisedAsANovelModule() {
        XCTAssertTrue(ModuleFileImport.looksLikeNovel("async function extractChapters(u) {}\nasync function extractText(u) {}"))
        XCTAssertFalse(ModuleFileImport.looksLikeNovel("async function extractChapters(u) {}\nasync function extractImages(u) {}\nfunction extractText(h) {}"))
    }

    // MARK: HTML

    private func lines(_ html: String) -> [String] {
        NovelHTML.paragraphs(from: html).map { $0.map(\.text).joined() }
    }

    func testParagraphsBreaksAndEntities() {
        XCTAssertEqual(lines("<p>One\n two</p><script>x()</script><p>&nbsp;</p><div>Caf&eacute;&#8217;s<br/>A &amp; B</div>"),
                       ["One two", "Café’s", "A & B"])
        XCTAssertEqual(lines("First line\n\nSecond line"), ["First line", "Second line"])
    }

    func testADescriptionLosesItsTags() {
        XCTAssertEqual(MangaDetailViewModel.plainText("<p>One &amp; two</p> <p>Three<br>Four < five</p>"), "One & two\nThree\nFour < five")
    }

    func testALessThanSignIsText() {
        XCTAssertEqual(lines("<p>I <3 you, a < b</p>"), ["I <3 you, a < b"])
        XCTAssertEqual(lines("<p>Cut off <b"), ["Cut off <b"])
    }

    func testEmphasisIsKept() {
        let runs = NovelHTML.paragraphs(from: "<p>a <em>b</em> <strong>c</strong></p>")[0]
        XCTAssertEqual(runs.filter(\.italic).map(\.text), ["b"])
        XCTAssertEqual(runs.filter(\.bold).map(\.text), ["c"])
    }

    func testPicturesKeepTheirPlaceAndRealAddress() {
        let html = #"<p>One<img alt="A &amp; B" src="data:image/gif;base64,R0" data-src='/i/1.jpg?a=1&amp;b=2'>two</p><noscript><img src="x.jpg"></noscript><img src=https://c.example/2.png><img src="javascript:x()"><img>"#
        let found = NovelHTML.paragraphs(from: html, page: URL(string: "https://a.example/novel/5"))
        XCTAssertEqual(found.map { $0[0].image?.absoluteString ?? $0[0].text },
                       ["One", "https://a.example/i/1.jpg?a=1&b=2", "two", "https://c.example/2.png"])
        XCTAssertEqual(found[1][0].text, "A & B")
    }

    // MARK: Pages

    func testAPictureFitsItsPageAndTakesOneCharacter() throws {
        let urls = try (0..<4).map { try XCTUnwrap(URL(string: "https://a.example/\($0)")) }
        func image(_ width: CGFloat, _ height: CGFloat) -> UIImage {
            UIGraphicsBeginImageContextWithOptions(CGSize(width: width, height: height), true, 1)
            defer { UIGraphicsEndImageContext() }
            return UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        }
        // Wide, far taller than a page, one that couldn't be loaded, and one on its way.
        let images = [urls[0]: image(1_000, 500), urls[1]: image(300, 5_000), urls[2]: UIImage()]
        let body = urls.flatMap { [[NovelRun(text: "", bold: false, italic: false, image: $0)], [NovelRun(text: "After", bold: false, italic: false)]] } // i18n-ignore: test fixture
        let size = CGSize(width: 340, height: 600)
        let text = NovelTypesetter.document(label: nil, title: "T", body: body, prefs: NovelPrefs(), images: images, imageHeight: size.height)
        XCTAssertEqual(text.length, NovelTypesetter.document(label: nil, title: "T", body: body, prefs: NovelPrefs()).length)
        let pages = NovelTypesetter.pages(of: text, size: size)
        XCTAssertEqual(pages.last.map(NSMaxRange), text.length)
        var sizes: [CGSize] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            guard let attachment = value as? NovelImageAttachment else { return }
            let bounds = attachment.attachmentBounds(for: nil, proposedLineFragment: CGRect(origin: .zero, size: size),
                                                     glyphPosition: .zero, characterIndex: 0)
            sizes.append(CGSize(width: bounds.width.rounded(), height: bounds.height.rounded()))
        }
        XCTAssertEqual(sizes, [CGSize(width: 340, height: 170), CGSize(width: 36, height: 600), .zero, CGSize(width: 340, height: 476)])
    }

    func testPagesHoldTheWholeChapterOnce() {
        let body = (0..<120).map { [NovelRun(text: "Paragraph \($0) 猫 " + String(repeating: "word ", count: 40), bold: false, italic: false)] } // i18n-ignore: test fixture
        let text = NovelTypesetter.document(label: nil, title: "T", body: body, prefs: NovelPrefs())
        let pages = NovelTypesetter.pages(of: text, size: CGSize(width: 340, height: 600))
        XCTAssertGreaterThan(pages.count, 5)
        XCTAssertEqual(pages.first?.location, 0)
        XCTAssertEqual(pages.last.map(NSMaxRange), text.length)
        for (page, next) in zip(pages, pages.dropFirst()) { XCTAssertEqual(NSMaxRange(page), next.location) }
    }

    // MARK: Place and progress

    @MainActor
    func testReadingIsSavedAndReopenedAtTheSamePlace() throws {
        let chapters = [1.0, 2].map { MangaChapter(href: "novel-test/\($0)", number: $0, label: "\(Int($0))", title: "The Door", group: nil, language: "") } // i18n-ignore: test fixture
        func context(_ resume: Double?) -> ReaderContext {
            ReaderContext(mangaTitle: "T", mangaHref: "novel-test", coverImage: "", moduleId: "none", chapters: chapters,
                          chapterIndex: 0, resumePage: nil, resumeFraction: resume, match: nil)
        }
        let progress = MangaProgressManager.shared
        defer {
            if let item = progress.lastRead(for: "novel-test") { progress.remove(item) }
            for chapter in chapters { progress.markChapterUnread(mangaHref: "novel-test", chapterHref: chapter.href) }
        }

        let session = NovelSession(context: context(nil))
        session.save()
        XCTAssertNil(progress.lastRead(for: "novel-test"), "nothing is saved before the text is there")
        session.place(inLength: 1_000)
        session.position = 250
        session.percent = 25
        session.save()
        let item = try XCTUnwrap(progress.lastRead(for: "novel-test"))
        XCTAssertEqual(item.pageFraction, 0.25)
        XCTAssertEqual(MangaProgressManager.progressFraction(pageIndex: item.pageIndex, totalPages: item.totalPages), 0.25)
        XCTAssertTrue(item.isNovel)
        XCTAssertFalse(progress.isChapterRead(mangaHref: "novel-test", chapterHref: chapters[0].href))

        let reopened = NovelSession(context: context(item.pageFraction))
        reopened.place(inLength: 1_000)
        XCTAssertEqual(reopened.position, 250)
        let number = "1"
        XCTAssertEqual(reopened.label, String(localized: "shared.chapter \(number)"))
    }

    func testReadingSavedBeforeNovelsStillLoads() throws {
        let old = Data(#"{"mangaTitle":"M","mangaHref":"h","coverImage":"","moduleId":"m","chapterHref":"c","chapterName":"1","chapterNumber":1,"pageIndex":3,"totalPages":20,"lastReadAt":0}"#.utf8)
        XCTAssertFalse(try JSONDecoder().decode(MangaReadingItem.self, from: old).isNovel)
    }
}

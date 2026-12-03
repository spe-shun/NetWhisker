import Foundation
import Testing
@testable import NetWhiskerCore

struct SiteIconDiscoveryTests {
    private let page = URL(string: "https://www.example.com/account/page")!

    @Test func baseAppliesToAllHeadLinksAndBodyDeclarationsAreIgnored() {
        let result = SiteIconDiscovery.html(#"""
        <html><head>
          <link rel="icon" sizes="64x64" href="icons/brand.png">
          <base href="/assets/">
          <link rel="apple-touch-icon" sizes="180x180" href="apple.png">
          <link rel="manifest" href="app.webmanifest">
        </head><body><link rel="icon" href="/body.png"></body></html>
        """#, baseURL: page)
        #expect(result.icons.map(\.url.absoluteString) == ["https://www.example.com/assets/icons/brand.png", "https://www.example.com/assets/apple.png"])
        #expect(result.manifests.map(\.absoluteString) == ["https://www.example.com/assets/app.webmanifest"])
    }
    @Test func ranksUsefulSizesAndKeepsSVGDeclarations() {
        let result = SiteIconDiscovery.html(#"""
        <head>
        <link rel="icon" href="/16.png" sizes="16x16">
        <link rel="icon" href="/unknown.ico">
        <link rel="icon" href="/32.png" sizes="32x32">
        <link rel="icon" href="/128.png" sizes="128x128">
        <link rel="icon" href="/64.png" sizes="64x64">
        <link rel="icon" type="image/svg+xml" href="/vector" sizes="any">
        </head>
        """#, baseURL: page)
        #expect(result.icons.map(\.url.path) == ["/64.png", "/vector", "/128.png", "/32.png", "/unknown.ico", "/16.png"])
        #expect(result.icons[1].mediaType == "image/svg+xml")
        #expect(result.icons[1].isScalable)
    }
    @Test func decodesEntitiesDeduplicatesAndUsesBestDeclaration() {
        let result = SiteIconDiscovery.html(#"""
        <link rel="icon" href="/icon.png?x=1&amp;y=2" sizes="16x16">
        <link rel="icon" href="&#47;icon.png?x=1&#38;y=2" sizes="64x64">
        <link rel="icon" href="&#x2f;other.png?mark=&quot;yes&quot;" sizes="32x32">
        """#, baseURL: page)
        #expect(result.icons.count == 2)
        #expect(result.icons[0].url.absoluteString == "https://www.example.com/icon.png?x=1&y=2")
        #expect(result.icons[0].pixelSizes == [64])
        #expect(result.icons[1].url.path == "/other.png")
        #expect(result.icons[1].url.query?.contains("mark=") == true)
    }
    @Test func ignoresCommentsScriptsTemplatesAndStyles() {
        let result = SiteIconDiscovery.html(#"""
        <head>
        <!-- <link rel="icon" href="/comment.png"> -->
        <script>const html = '<link rel="icon" href="/script.png">';</script>
        <style>content: '<link rel="icon" href="/style.png">';</style>
        <template><link rel="icon" href="/template.png"></template>
        <link rel="shortcut ICON" href="/real.png">
        </head>
        """#, baseURL: page)
        #expect(result.icons.map(\.url.path) == ["/real.png"])
    }
    @Test func acceptsDeclaredHTTPSCDNAndFirstBaseOnly() {
        let result = SiteIconDiscovery.html(#"""
        <head><base href="https://cdn.example.net/site/"><base href="https://ignored.example.net/">
        <link rel="icon" href="brand.svg"><link rel="manifest" href="../app.webmanifest"></head>
        """#, baseURL: page)
        #expect(result.icons.first?.url.absoluteString == "https://cdn.example.net/site/brand.svg")
        #expect(result.icons.first?.isScalable == true)
        #expect(result.manifests.first?.absoluteString == "https://cdn.example.net/app.webmanifest")
    }
    @Test func unsafeEntityEncodedAddressesAndBaseAreRejected() {
        let result = SiteIconDiscovery.html(#"""
        <head><base href="https://127.0.0.1/">
        <link rel="icon" href="file:///etc/passwd"><link rel="icon" href="data:image/svg+xml,x">
        <link rel="icon" href="&#106;avascript:alert(1)"><link rel="icon" href="http://www.example.com/icon.png">
        <link rel="icon" href="https://user:password@cdn.example.net/icon.png">
        <link rel="icon" href="https://127.0.0.1/icon.png"><link rel="icon" href="https://router.local/icon.png">
        <link rel="manifest" href="https://cdn.example.net:444/app.webmanifest">
        <link rel="icon" href="/safe.png"></head>
        """#, baseURL: page)
        #expect(result.icons.map(\.url.absoluteString) == ["https://www.example.com/safe.png"])
        #expect(result.manifests.isEmpty)
    }
    @Test func manifestResolvesAgainstManifestURLAndPrefersAnyToMaskable() {
        let json = Data(#"""
        {"icons":[
          {"src":"mask.png","sizes":"64x64","purpose":"maskable"},
          {"src":"../any32.png","sizes":"32x32","purpose":"any"},
          {"src":"/vector.svg","sizes":"any","type":"image/svg+xml","purpose":"maskable any"},
          {"src":"default.png","sizes":"64x64"},
          {"src":"mono.png","sizes":"64x64","purpose":"monochrome"}
        ]}
        """#.utf8)
        let icons = SiteIconDiscovery.manifest(json, baseURL: URL(string: "https://cdn.example.net/app/site.webmanifest")!)
        #expect(icons.map(\.url.absoluteString) == ["https://cdn.example.net/vector.svg", "https://cdn.example.net/app/default.png", "https://cdn.example.net/any32.png", "https://cdn.example.net/app/mask.png"])
        #expect(icons.last?.purpose == .maskable)
        #expect(icons[0].purpose == .any)
    }
    @Test func manifestSkipsMalformedAndUnsafeEntriesWithoutDiscardingValidOnes() {
        let json = Data(#"""
        {"icons":[null,12,{"src":false},{"src":"https://localhost.localdomain/x.png"},
          {"src":"http://cdn.example.net/x.png"},{"src":"https://u:p@example.com/x.png"},
          {"src":"safe.png","sizes":"999999999999999999999x1 0x0 invalid 32x32 64x64"},
          {"src":"safe.png","sizes":"16x16"}]}
        """#.utf8)
        let icons = SiteIconDiscovery.manifest(json, baseURL: page)
        #expect(icons.count == 1)
        #expect(icons.first?.pixelSizes == [32, 64])
        #expect(icons.first?.url.absoluteString == "https://www.example.com/account/safe.png")
    }
    @Test func boundedCandidatesAndManifestLinksRemainDeterministic() {
        let html = "<head>" + (0..<30).map { "<link rel='icon' sizes='64x64' href='/\($0).png'><link rel='manifest' href='/\($0).json'>" }.joined() + "</head>"
        let limited = SiteIconDiscovery.html(html, baseURL: page, limit: 4)
        #expect(limited.icons.map(\.url.path) == ["/0.png", "/1.png", "/2.png", "/3.png"])
        #expect(limited.manifests.count == 2)
        #expect(SiteIconDiscovery.html(html, baseURL: page, limit: 100).icons.count == 16)
        #expect(SiteIconDiscovery.html(html, baseURL: page, limit: -1).icons.isEmpty)
        #expect(SiteIconDiscovery.manifest(Data("not JSON".utf8), baseURL: page).isEmpty)
    }
    @Test func metaAttributeContentAndBodyHeadDoNotDeclareIcons() {
        let insideAttribute = SiteIconDiscovery.html(#"<head><meta name="example" content='<link rel="icon" href="/fake.png">'><link rel="icon" href="/actual.png"></head>"#, baseURL: page)
        #expect(insideAttribute.icons.map(\.url.path) == ["/actual.png"])
        let insideBody = SiteIconDiscovery.html(#"<body><head><link rel="icon" href="/fake.png"></head></body>"#, baseURL: page)
        #expect(insideBody.icons.isEmpty)
    }
    @Test func incompleteHeadAndUnquotedAttributesWork() {
        let result = SiteIconDiscovery.html("<head><link REL=ICON SIZES=64X64 HREF=/icon.png><link rel=manifest href=app.json>", baseURL: page)
        #expect(result.icons.first?.url.path == "/icon.png")
        #expect(result.icons.first?.pixelSizes == [64])
        #expect(result.manifests.first?.absoluteString == "https://www.example.com/account/app.json")
    }
}

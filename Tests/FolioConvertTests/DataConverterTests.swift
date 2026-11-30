import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import FolioCode
import Testing

@testable import FolioConvert

@Suite("Data conversions", .timeLimit(.minutes(1)))
struct DataConverterTests {
    func write(_ text: String, to url: URL) throws { try Data(text.utf8).write(to: url) }
    func read(_ path: String?) throws -> String { try String(contentsOf: URL(fileURLWithPath: try #require(path)), encoding: .utf8) }
    func output(_ r: ConvertResult) throws -> URL { URL(fileURLWithPath: try #require(r.output)) }
    func json(_ text: String) throws -> String { DataTools.json(try DataTools.parseJSON(Data(text.utf8)), pretty: false) }

    @Test("TOML spec examples: inline tables, arrays of tables, dotted keys, strings, numbers and dates")
    func toml() throws {
        let toml = #"""
            # This is a TOML document
            title = "TOML Example"
            "quoted key" = 'literal \n'
            numbers = [0xDEAD_BEEF, 0o755, 0b1101, 1_000, +3.5, -1e-3, 5e+22]
            multi = """
            Roses are red\
               Violets are blue"""
            lit = '''
            C:\path\'''

            [owner]
            name = "Tom Preston-Werner"
            dob = 1979-05-27T07:32:00-08:00
            day = 1979-05-27
            local = 1979-05-27 07:32:00

            [database]
            enabled = true
            ports = [ 8000, 8001, 8002 ]
            data = [ ["delta", "phi"], [3.14] ]
            temp_targets = { cpu = 79.5, case = 72.0 }
            site."google.com" = true

            [servers.alpha]
            ip = "10.0.0.1"

            [[products]]
            name = "Hammer"
            sku = 738594937

            [[products]]  # empty table within the array

            [[products]]
            name = "Nail"
            color = "gray"
            """#
        let tree = try DataTools.parseTOML(Data(toml.utf8))
        let text = DataTools.json(tree, pretty: false)
        #expect(
            text
                == #"{"title":"TOML Example","quoted key":"literal \\n","numbers":[3735928559,493,13,1000,3.5,-1e-3,5e+22],"multi":"Roses are redViolets are blue","lit":"C:\\path\\","owner":{"name":"Tom Preston-Werner","dob":"1979-05-27T07:32:00-08:00","day":"1979-05-27","local":"1979-05-27T07:32:00"},"database":{"enabled":true,"ports":[8000,8001,8002],"data":[["delta","phi"],[3.14]],"temp_targets":{"cpu":79.5,"case":72.0},"site":{"google.com":true}},"servers":{"alpha":{"ip":"10.0.0.1"}},"products":[{"name":"Hammer","sku":738594937},{},{"name":"Nail","color":"gray"}]}"#
        )
        // And back: TOML written from the tree reads as the same tree.
        let again = try DataTools.parseTOML(Data(try DataTools.toml(tree).utf8))
        #expect(DataTools.json(again, pretty: false) == text)
    }

    @Test("Invalid TOML is refused", arguments: ["a = 1\na = 2", "[t]\n[t]", "x = 01", "s = \"open", "k = inf", "= 1"])
    func badTOML(_ text: String) {
        #expect(throws: DataTools.Failure.self) { try DataTools.parseTOML(Data(text.utf8)) }
    }

    @Test("TOML → JSON → TOML through the engine")
    func tomlEngine() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "config.toml")
        try write("name = \"folio\"\n[build]\njobs = 2\n", to: input)
        let result = await convert(input, to: .json, into: folder)
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(result.verification?.passed == true)
        #expect(try read(result.output) == "{\n  \"name\": \"folio\",\n  \"build\": {\n    \"jobs\": 2\n  }\n}\n")
        let back = await convert(try output(result), to: .toml, into: folder.appending(path: "out"))
        #expect(back.status == .ok, "\(String(describing: back.error))")
        #expect(try read(back.output) == "name = \"folio\"\n\n[build]\njobs = 2\n")
    }

    @Test("Absurdly nested JSON and TOML are refused instead of overflowing the stack")
    func deepNesting() {
        let json = String(repeating: "[", count: 200_000)
        #expect(throws: DataTools.Failure.self) { try DataTools.parseJSON(Data(json.utf8)) }
        let toml = "a = " + String(repeating: "[", count: 200_000)
        #expect(throws: DataTools.Failure.self) { try DataTools.parseTOML(Data(toml.utf8)) }
        // The limit leaves room for real files.
        let deep = String(repeating: "[", count: 128) + String(repeating: "]", count: 128)
        #expect(throws: Never.self) { try DataTools.parseJSON(Data(deep.utf8)) }
    }

    @Test("JSON5 and JSONC become JSON")
    func json5() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "settings.jsonc")
        try write("// comment\n{a: 1, /* x */ 'b': 'it\\'s', c: [0x1F, .5, +2,], }\n", to: input)
        let result = await convert(input, to: .json, into: folder)
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(try json(try read(result.output)) == #"{"a":1,"b":"it's","c":[31,0.5,2]}"#)
        #expect(throws: DataTools.Failure.self) { try DataTools.parseJSON(Data("[1,]".utf8)) }
    }

    @Test("plist: binary ↔ XML, and JSON")
    func plist() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "Info.plist")
        let dict: [String: Any] = ["CFBundleName": "Folio", "Count": 3, "Ratio": 1.5, "On": true, "Tags": ["a", "b"]]
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: input)

        let binary = await convert(input, to: .plist, verify: true, into: folder.appending(path: "bin"))
        #expect(binary.status == .ok, "\(String(describing: binary.error))")
        #expect(binary.verification?.passed == true)
        #expect(try Data(contentsOf: try output(binary)).starts(with: Array("bplist".utf8)))

        let xml = await convert(try output(binary), to: .xml, into: folder.appending(path: "xml"))
        #expect(xml.status == .ok)
        #expect(try read(xml.output).contains("<key>CFBundleName</key>"))

        let jsonResult = await convert(input, to: .json, into: folder.appending(path: "json"))
        #expect(jsonResult.status == .ok)
        #expect(try json(try read(jsonResult.output)) == #"{"CFBundleName":"Folio","Count":3,"On":true,"Ratio":1.5,"Tags":["a","b"]}"#)

        let fromJSON = await convert(try output(jsonResult), to: .plist, into: folder.appending(path: "back"))
        #expect(fromJSON.status == .ok, "\(String(describing: fromJSON.error))")
        let back =
            try PropertyListSerialization.propertyList(from: try Data(contentsOf: try output(fromJSON)), format: nil) as? [String: Any]
        #expect(back?["Count"] as? Int == 3 && back?["Ratio"] as? Double == 1.5 && back?["On"] as? Bool == true)
    }

    @Test("JSON → plist and TOML keep key order and list the nulls they drop")
    func keyOrderAndNulls() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "config.json")
        try write(#"{"zeta": 1, "alpha": {"port": null, "host": "a<b"}, "list": [1, null], "mid": 2.5}"#, to: input)
        let plist = await convert(input, to: .plist, into: folder.appending(path: "plist"))
        #expect(plist.status == .ok, "\(String(describing: plist.error))")
        let text = try read(plist.output)
        let order = ["<key>zeta</key>", "<key>alpha</key>", "<key>host</key>", "<key>list</key>", "<key>mid</key>"]
        let positions = order.compactMap { text.range(of: $0)?.lowerBound }
        #expect(positions.count == order.count && positions == positions.sorted())
        #expect(!text.contains("<key>port</key>") && text.contains("a&lt;b"))
        #expect(plist.dropped == ["null at alpha.port", "null at list[1]"])
        let back = try PropertyListSerialization.propertyList(from: try Data(contentsOf: try output(plist)), format: nil) as? [String: Any]
        #expect(back?["mid"] as? Double == 2.5 && (back?["list"] as? [Int]) == [1])

        let toml = await convert(input, to: .toml, into: folder.appending(path: "toml"))
        #expect(toml.status == .ok, "\(String(describing: toml.error))")
        #expect(toml.dropped == ["null at alpha.port", "null at list[1]"])
    }

    @Test("XML ↔ JSON keeps attributes, repeated children and text")
    func xml() async throws {
        let folder = try scratchFolder()
        let input = folder.appending(path: "feed.xml")
        try write(
            "<feed version=\"2\">\n        <item id=\"1\">One</item>\n        <item id=\"2\">Two</item>\n        <title>News</title>\n</feed>\n",
            to: input)
        let result = await convert(input, to: .json, into: folder)
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(
            try json(try read(result.output))
                == ##"{"feed":{"@version":"2","item":[{"@id":"1","#text":"One"},{"@id":"2","#text":"Two"}],"title":"News"}}"##)
        let back = await convert(try output(result), to: .xml, into: folder.appending(path: "out"))
        #expect(back.status == .ok)
        #expect(try read(back.output).contains("<item id=\"2\">Two</item>"))
        let minified = await convert(input, to: .xml, into: folder.appending(path: "min"))
        #expect(minified.status == .ok, "\(String(describing: minified.error))")
        #expect(minified.verification?.passed == true)
    }

    @Test("External entities are never loaded")
    func externalEntities() async throws {
        let folder = try scratchFolder()
        let secret = folder.appending(path: "secret.txt")
        try write("TOP-SECRET-CONTENT", to: secret)
        let input = folder.appending(path: "evil.xml")
        try write("<?xml version=\"1.0\"?>\n<!DOCTYPE r [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]>\n<r><v>&x;</v></r>\n", to: input)
        let result = await convert(input, to: .json, into: folder.appending(path: "out"))
        #expect(result.status == .ok, "\(String(describing: result.error))")
        #expect(try !read(result.output).contains("TOP-SECRET"))
        let minified = await convert(input, to: .xml, into: folder.appending(path: "min"))
        if minified.status == .ok { #expect(try !read(minified.output).contains("TOP-SECRET")) }

        let gpx = folder.appending(path: "evil.gpx")
        try write(
            "<?xml version=\"1.0\"?>\n<!DOCTYPE gpx [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]>\n<gpx><wpt lat=\"1\" lon=\"2\"><name>&x;</name></wpt></gpx>\n",
            to: gpx)
        let csv = await convert(gpx, to: .csv, into: folder.appending(path: "gpx"))
        if csv.status == .ok { #expect(try !read(csv.output).contains("TOP-SECRET")) }
    }

    @Test("YAML is recognised but not converted")
    func yaml() {
        #expect(DataConverter.targets(from: .yaml).isEmpty)
    }
}

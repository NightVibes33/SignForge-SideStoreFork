import Foundation

func check(_ condition: @autoclosure () throws -> Bool, _ message: String) rethrows {
    if try !condition() { fatalError(message) }
}
func rejects(_ action: () throws -> Void) -> Bool {
    do { try action(); return false } catch { return true }
}
let base = Date(timeIntervalSince1970: 1700000000)
func record(_ source: String, _ bundle: String, name: String = "Sample",
            age: TimeInterval = 0, updated: TimeInterval? = nil, icon: String? = nil) -> FavoriteRecord {
    FavoriteRecord(id:.init(sourceIdentifier:source,bundleIdentifier:bundle), name:name,
                   sourceName:source, version:"1.0", iconURL:icon.flatMap(URL.init(string:)),
                   savedAt:base.addingTimeInterval(age), updatedAt:updated.map(base.addingTimeInterval(_:)))
}
let a = record("first.test/store", "com.app.same", icon:"https://assets.example/a.png")
let b = record("second.test/store", "com.app.same", name:"Bêta", age:60, updated:-300)
let c = record("first.test/store", "com.app.other", name:"Other", age:30, updated:90)
let delimiter1 = FavoriteKey(sourceIdentifier:"a|b",bundleIdentifier:"c")
let delimiter2 = FavoriteKey(sourceIdentifier:"a",bundleIdentifier:"b|c")
let unicode1 = FavoriteKey(sourceIdentifier:"example.test/caf\u{00E9}",bundleIdentifier:"com.test")
let unicode2 = FavoriteKey(sourceIdentifier:"example.test/cafe\u{0301}",bundleIdentifier:"com.test")
check(Set([a.id,b.id,c.id,delimiter1,delimiter2,unicode1,unicode2]).count == 7, "Collapsed exact identities.")
check(FavoriteKey(sourceIdentifier:"Case",bundleIdentifier:"app") != FavoriteKey(sourceIdentifier:"case",bundleIdentifier:"app"), "Changed catalog case.")
let original = [a,b,c]
try check(FavoritesCollection.decode(FavoritesCollection.encode(original), imported:false) == original,"Local file lost metadata.")
let exported = try FavoritesCollection.encode(original,portable:true)
let exportString = String(decoding:exported,as:UTF8.self)
check(!exportString.contains("iconURL") && !exportString.contains("downloadURL") && !exportString.contains("https://assets"),"Portable data leaked URL.")
let imported = try FavoritesCollection.decode(exported,imported:true)
check(imported.count == 3 && imported.allSatisfy { $0.iconURL == nil }, "Import restored remote URL.")
let raw = try FavoritesCollection.encode([a,b])
let doc = try JSONSerialization.jsonObject(with:raw) as! [String:Any]
let rows = doc["records"] as! [[String:Any]]
var duplicate = rows[0]
duplicate["name"] = "Spoofed duplicate"
duplicate["iconURL"] = "file:///etc/passwd"
let duplicateData = try JSONSerialization.data(withJSONObject:["version":1, "records":[rows[0],duplicate,rows[1]]])
let merged = try FavoritesCollection.merging(duplicateData,with:[a,c])
check(merged.count == 3 && merged[0] == a && merged[1] == c && merged[2].id == b.id && merged[2].iconURL == nil,
      "Import altered existing trusted/local snapshot or lost other-source app.")
check(rejects { _ = try FavoritesCollection.decode(duplicateData,imported:false) }, "Malformed local duplicates accepted.")
var malicious = rows[0]
malicious["iconURL"] = "http://127.0.0.1/private"
malicious["downloadURL"] = "https://bad.example/payload.ipa"
let maliciousData = try JSONSerialization.data(withJSONObject:["version":1,"records":[malicious]])
try check(FavoritesCollection.decode(maliciousData,imported:true)[0].iconURL == nil,"Imported URL survived.")
for unstableURL in ["file:///tmp/icon.png","https://user:pass@host.example/a.png","https://host.example/a.png?token=secret",
                    "https://host.example/a.ipa", "http://host.example/a.png","https://127.0.0.1/icon.png","https://test.local/icon.png"] {
    check(FavoriteValidation.safeLocalIcon(URL(string:unstableURL)) == nil, "Accepted unsafe icon: \(unstableURL)")
}
let updatedA = FavoriteRecord(id:a.id,name:"Updated",sourceName:a.sourceName,version:"2.0",savedAt:base+500,updatedAt:base+600)
let refreshed = try FavoritesCollection.refreshed(original,with:[updatedA,record("unknown.test","unknown.app")])
check(refreshed.count == original.count && refreshed[0].savedAt == a.savedAt && refreshed[0].name == "Updated" && refreshed[0].version == "2.0"
      && refreshed[1] == b && refreshed[2] == c,"Metadata refresh changed membership or pinned timestamp.")
check(FavoritesCollection.filtered(original,query:"beTa",sort:.name).map(\.id) == [b.id],"Accent-insensitive search failed.")
check(FavoritesCollection.filtered(original,query:"com.app.same",sort:.recent).map(\.id) == [b.id,a.id],"Search lost duplicate bundle across sources.")
check(FavoritesCollection.filtered(original,query:"",sort:.updated).map(\.id) == [c.id,a.id,b.id],"Updated ordering incorrect.")
check(FavoritesCollection.filtered(original,query:"",sort:.recent).map(\.id) == [b.id,c.id,a.id],"Saved ordering incorrect.")
for wrong in ["{}", "{\"version\":2,\"records\":[]}", "{\"version\":1,\"records\":[null]}", "[]"] {
    check(rejects { _ = try FavoritesCollection.decode(Data(wrong.utf8),imported:true) }, "Malformed or unsupported data.")
}
check(rejects { _ = try FavoritesCollection.decode(Data(count:FavoritesCollection.maxBytes+1), imported:true) }, "Oversized import.")
var invalid = a; invalid.name = String(repeating:"e\u{0301}",count:300)
check(rejects { _ = try FavoritesCollection.encode([invalid]) }, "Oversized display metadata.")
check(rejects { _ = try FavoritesCollection.encode([record("a\u{0000}b","com.app")]) }, "Invalid identity.")
check(rejects { _ = try FavoritesCollection.encode([record("a","")]) }, "Missing bundle identity.")
check(rejects { _ = try FavoritesCollection.encode([FavoriteRecord(id:a.id,name:a.name,sourceName:a.sourceName,savedAt:Date(timeIntervalSince1970:-1))]) }, "Invalid date.")
let huge = (0...FavoritesCollection.maxRecords).map { record("limit.test","app.\($0)") }
check(rejects { _ = try FavoritesCollection.encode(huge) }, "Unbounded record count.")
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("favorites-tests-\(UUID().uuidString)", isDirectory:true)
defer { try? FileManager.default.removeItem(at:folder) }
let store = FavoritesStore(url:folder.appendingPathComponent("Favorites-v1.json"))
try check(store.load().isEmpty, "Missing file not treated as initial empty state.")
try store.save(original)
try check(FavoritesStore(url:store.url).load() == original, "Relaunch failed.")
let bytes = try Data(contentsOf:store.url)
check(rejects { try store.save([invalid]) }, "Invalid save succeeded.")
try check(Data(contentsOf:store.url) == bytes, "Validation error replaced existing disk data.")
let corrupt = Data("broken JSON".utf8)
try corrupt.write(to:store.url,options:.atomic)
check(rejects { _ = try store.load() }, "Corrupted persistence erased silently.")
try check(Data(contentsOf:store.url) == corrupt, "Corrupted file modified on read.")
print("PASS: exact composite keys (including separator and Unicode), backup safety, import dedup/limits, metadata refresh, sorting/search, atomic save/relaunch and corruption preservation")

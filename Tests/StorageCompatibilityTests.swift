import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import Merche

// Keep these fixtures independent of the current Codable property names.
final class StorageCompatibilityTests: XCTestCase {
    func testKeychainSessionPreservesExpiryAndSubject() throws {
        let data = Data("""
            {
                "cliente": "test-client",
                "idSesion": "00000000-0000-0000-0000-000000000001",
                "tokens": {"access_token": "fixture", "token_type": "Bearer"},
                "vence": 100,
                "sujeto": "test-subject"
            }
            """.utf8)
        let session = try JSONDecoder().decode(SavedSession.self, from: data)
        XCTAssertEqual(session.expiresAt, Date(timeIntervalSinceReferenceDate: 100))
        XCTAssertEqual(session.subject, "test-subject")
        try assertSameJSON(data, JSONEncoder().encode(session))
    }

    func testSavedRequestIdentifiersRoundTripThroughDefaults() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data("""
            {
                "nombre": "test-app", "version": "1", "sistema": "macOS",
                "versionSistema": "14", "sdk": "2", "agentePersonalizado": "Test/1"
            }
            """.utf8)
        defaults.set(data, forKey: "identificadoresApp")
        let identifiers = AppIdentifiers.read(from: defaults)
        XCTAssertEqual(identifiers.userAgent, "Test/1")
        defaults.removeObject(forKey: "identificadoresApp")
        identifiers.save(in: defaults)
        try assertSameJSON(data, XCTUnwrap(defaults.data(forKey: "identificadoresApp")))
    }

    func testServiceSnapshotPreservesTypedReceiptsAndFileLayout() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = directory.appending(path: "Instantaneas")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = folder.appending(path: ImageCache.digest("test-account") + ".json")
        let data = Data("""
            {
                "acceso": "test-access",
                "copia": {
                    "datos": {
                        "version": 1, "garage": {"assignedVehicles": [{"vin": "V1"}]},
                        "consumptionByVehicle": {}, "statusByVehicle": {"V1": {"soc": 0}}
                    },
                    "listado": 1, "consumos": {"V1": 2},
                    "recepciones": {"V1": ["tipada", {"porConsulta": true, "instante": 4, "medicion": 3}]}
                }
            }
            """.utf8)
        try data.write(to: file)
        let store = SnapshotStore(directory: directory)
        let snapshot = try XCTUnwrap(store.read(account: "test-account", access: "test-access"))
        let receipt = try XCTUnwrap(snapshot.receipts["V1"]?[.typed])
        XCTAssertTrue(receipt.fromQuery)
        XCTAssertEqual(receipt.measuredAt, Date(timeIntervalSinceReferenceDate: 3))
        XCTAssertEqual(snapshot.data.statusByVehicle["V1"]?["soc"], .int(0))
        try FileManager.default.removeItem(at: file)
        store.save(snapshot, account: "test-account", access: "test-access") { XCTFail("Could not save snapshot") }
        SnapshotStore.waitForWrites()
        try assertSameJSON(data, Data(contentsOf: file))
    }

    func testImageCachePreservesValidatorsAndTopViewLayers() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/car"))
        let fields: [String: Any] = [
            "original": Data([1]), "versionCatalogo": "1", "destinoHTTP": ImageCache.digest(url.absoluteString),
            "eTagHTTP": "tag", "ultimaModificacion": "Mon, 14 Dec 2026 08:00:00 GMT", "conservaComponentesCenitales": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0)
        let entry = try PropertyListDecoder().decode(ImageCache.Entry.self, from: data)
        XCTAssertEqual(VehicleViewpoint.topView.rawValue, "cenital")
        XCTAssertEqual(entry.request(url).value(forHTTPHeaderField: "If-None-Match"), "tag")
        XCTAssertEqual(entry.preservesTopViewComponents, true)
        let encoded = try PropertyListEncoder().encode(entry)
        let result = try PropertyListSerialization.propertyList(from: encoded, format: nil) as? NSDictionary
        XCTAssertEqual(result, fields as NSDictionary)
    }

    private func assertSameJSON(_ expected: Data, _ actual: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(JSONValue.self, from: actual), try decoder.decode(JSONValue.self, from: expected),
                       file: file, line: line)
    }
}

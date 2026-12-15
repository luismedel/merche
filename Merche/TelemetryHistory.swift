import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

struct HistoryEntry {
    let vehicle: String
    let name: String
    let branch: String
    let key: String
    let unitSymbol: String
    let value: JSONValue
    let number: Double?
    let segment: UUID
}

struct HistoryVehicle: Identifiable {
    let id: String
    let name: String
}

struct HistorySummary {
    var signals = 0
    var readings: Int64 = 0
    var first: Date?
    var last: Date?
}

struct HistorySignal: Identifiable {
    let id: Int64
    let key: String
    let branch: String
    let unitSymbol: String
    var label: String {
        [SignalNames.title(key), SignalNames.branchSuffix(branch), MeasurementUnit.label(unitSymbol)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct HistoryPoint: Identifiable {
    let id: Int64
    let timestamp: Date
    let value: Double
    let segment: String
}

struct HistoryChange: Identifiable {
    let id: Int64
    let timestamp: Date
    let value: JSONValue
}

struct HistoryPeriod {
    let domain: ClosedRange<Date>
    let points: [HistoryPoint]
    let numericCount: Int
    let changes: [HistoryChange]
    let hasMoreChanges: Bool
}

enum HistoryRange: String, CaseIterable {
    case hour = "1 h", sixHours = "6 h", day = "24 h", week = "7 días", month = "30 días", all = "Todo", dates = "Personalizado"

    func bounds(now: Date, fromTime: Date, untilTime: Date) -> ClosedRange<Date>? {
        let hours: Int
        switch self {
        case .hour: hours = 1
        case .sixHours: hours = 6
        case .day: hours = 24
        case .week: hours = 168
        case .month: hours = 720
        case .all: return nil
        case .dates:
            let start = Calendar.current.dateInterval(of: .minute, for: fromTime)?.start ?? fromTime
            let end = Calendar.current.dateInterval(of: .minute, for: untilTime)?.end ?? untilTime
            return start...max(start, end.addingTimeInterval(-0.000001))
        }
        return now.addingTimeInterval(-Double(hours * 3600))...now
    }
}

private struct HistoryError: LocalizedError {
    let reason: String
    var errorDescription: String? { tr("No se pudo acceder al histórico de telemetría. ") + reason }
}

private final class SQLiteQuery {
    let stmt: OpaquePointer
    let db: OpaquePointer

    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let pointer else {
            throw HistoryError(reason: String(cString: sqlite3_errmsg(db)))
        }
        stmt = pointer
    }
    deinit { sqlite3_finalize(stmt) }

    func reset() { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
    func check(_ code: Int32) throws {
        if code != SQLITE_OK { throw HistoryError(reason: String(cString: sqlite3_errmsg(db))) }
    }
    func text(_ value: String, _ i: Int32) throws {
        try check(sqlite3_bind_text(stmt, i, value, Int32(value.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
    }
    func integer(_ value: Int64, _ i: Int32) throws { try check(sqlite3_bind_int64(stmt, i, value)) }
    func real(_ value: Double, _ i: Int32) throws { try check(sqlite3_bind_double(stmt, i, value)) }
    func data(_ value: Data, _ i: Int32) throws {
        try value.withUnsafeBytes { bytes in
            try check(sqlite3_bind_blob(stmt, i, bytes.baseAddress, Int32(bytes.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
        }
    }
    @discardableResult func step() throws -> Bool {
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw HistoryError(reason: String(cString: sqlite3_errmsg(db)))
        }
    }
    func string(_ i: Int32) -> String {
        guard let bytes = sqlite3_column_text(stmt, i) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, i))), as: UTF8.self)
    }
}

private final class ReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isActive: Bool { lock.withLock { !cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

// Reads use a separate WAL snapshot. Commit each frame in one transaction.
final class TelemetryHistory: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "Merche.history", qos: .utility)
    private let reader = DispatchQueue(label: "Merche.historyQueries", qos: .userInitiated)
    private var db: OpaquePointer?
    private var path: String { directory.appending(path: "telemetria.sqlite").path }
    init(directory: URL) { self.directory = directory }
    deinit { if let db { sqlite3_close(db) } }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw HistoryError(reason: String(cString: sqlite3_errmsg(db)))
        }
    }

    private func openDatabase() throws -> OpaquePointer {
        if let db { return db }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        let result = sqlite3_open(path, &connection)
        guard result == SQLITE_OK, let connection else {
            let error = connection.map { String(cString: sqlite3_errmsg($0)) } ?? tr("No se pudo abrir la base local.")
            sqlite3_close(connection)
            throw HistoryError(reason: error)
        }
        do {
            sqlite3_busy_timeout(connection, 3000)
            try execute(connection, """
                PRAGMA journal_mode=WAL;
                BEGIN;
                CREATE TABLE IF NOT EXISTS vehiculos(id TEXT PRIMARY KEY, nombre TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS series(id INTEGER PRIMARY KEY, vehiculo TEXT NOT NULL, rama TEXT NOT NULL,
                    clave TEXT NOT NULL, unidad TEXT NOT NULL, UNIQUE(vehiculo,rama,clave,unidad));
                CREATE TABLE IF NOT EXISTS muestras(id INTEGER PRIMARY KEY, serie INTEGER NOT NULL, tiempo REAL NOT NULL,
                    numero REAL, tramo TEXT NOT NULL, valor BLOB NOT NULL);
                CREATE INDEX IF NOT EXISTS muestras_periodo ON muestras(serie,tiempo);
                COMMIT;
                """)
            db = connection
            return connection
        } catch { sqlite3_close(connection); throw error }
    }

    func save(_ batch: [HistoryEntry], at date: Date, error: @escaping (Error) -> Void) {
        guard !batch.isEmpty else { return }
        queue.async {
            do { try self.insert(batch, at: date, in: self.openDatabase()) }
            catch let failure { error(failure) }
        }
    }

    func waitForWrites() { queue.sync {} }

    private func insert(_ batch: [HistoryEntry], at date: Date, in db: OpaquePointer) throws {
        let vehicle = try SQLiteQuery(db, "INSERT INTO vehiculos VALUES(?,?) ON CONFLICT(id) DO UPDATE SET nombre=excluded.nombre WHERE nombre<>excluded.nombre")
        let seriesData = try SQLiteQuery(db, "INSERT OR IGNORE INTO series(vehiculo,rama,clave,unidad) VALUES(?,?,?,?)")
        let sample = try SQLiteQuery(db, """
            INSERT INTO muestras(serie,tiempo,numero,tramo,valor)
            SELECT id,?,?,?,? FROM series WHERE vehiculo=? AND rama=? AND clave=? AND unidad=?
            """)
        let encoder = JSONEncoder()
        try execute(db, "BEGIN IMMEDIATE")
        do {
            var vehicles = Set<String>()
            for e in batch {
                if vehicles.insert(e.vehicle).inserted {
                    vehicle.reset()
                    try vehicle.text(e.vehicle, 1)
                    try vehicle.text(e.name, 2)
                    try vehicle.step()
                }
                seriesData.reset()
                sample.reset()
                for (i, text) in [e.vehicle, e.branch, e.key, e.unitSymbol].enumerated() {
                    try seriesData.text(text, Int32(i + 1))
                    try sample.text(text, Int32(i + 5))
                }
                try seriesData.step()
                try sample.real(date.timeIntervalSince1970, 1)
                if let number = e.number { try sample.real(number, 2) }
                try sample.text(e.segment.uuidString, 3)
                try sample.data(encoder.encode(e.value), 4)
                try sample.step()
            }
            try execute(db, "COMMIT")
        } catch { try? execute(db, "ROLLBACK"); throw error }
    }

    private func read<T>(_ operation: @escaping (OpaquePointer) throws -> T) async throws -> T {
        let cancellation = ReadCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    do { _ = try self.openDatabase() }
                    catch { continuation.resume(throwing: error); return }
                    self.reader.async {
                        continuation.resume(with: Result {
                            guard cancellation.isActive else { throw CancellationError() }
                            var connection: OpaquePointer?
                            let status = sqlite3_open_v2(self.path, &connection, SQLITE_OPEN_READONLY, nil)
                            defer { sqlite3_close(connection) }
                            guard status == SQLITE_OK, let connection else {
                                throw HistoryError(reason: tr("No se pudo consultar la base local."))
                            }
                            sqlite3_progress_handler(connection, 4096, { pointer in
                                guard let pointer else { return 0 }
                                return Unmanaged<ReadCancellation>.fromOpaque(pointer).takeUnretainedValue().isActive ? 0 : 1
                            }, Unmanaged.passUnretained(cancellation).toOpaque())
                            defer { withExtendedLifetime(cancellation) { sqlite3_progress_handler(connection, 0, nil, nil) } }
                            try self.execute(connection, "BEGIN")
                            return try operation(connection)
                        })
                    }
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    func vehicles() async throws -> [HistoryVehicle] {
        try await read { db in
            let q = try SQLiteQuery(db, "SELECT id,nombre FROM vehiculos ORDER BY nombre,id")
            var array: [HistoryVehicle] = []
            while try q.step() { array.append(.init(id: q.string(0), name: q.string(1))) }
            return array
        }
    }

    // On the first launch after an upgrade, use the (serie, tiempo) index
    // to read only the last value of each series, even with years of samples.
    func mergeValues(_ snapshot: ServiceSnapshot, vehicles: [Vehicle]) async throws -> ServiceSnapshot {
        guard !vehicles.isEmpty, FileManager.default.fileExists(atPath: path) else { return snapshot }
        return try await read { db in
            var result = snapshot
            let decoder = JSONDecoder()
            let q = try SQLiteQuery(db, """
                SELECT s.rama, s.clave, m.tiempo, m.valor
                FROM series s JOIN muestras m ON m.id = (
                    SELECT id FROM muestras WHERE serie=s.id ORDER BY tiempo DESC, id DESC LIMIT 1
                )
                WHERE s.vehiculo IN (?,?) AND s.clave NOT IN ('full_update','fin_or_vin')
                ORDER BY m.tiempo DESC, m.id DESC
                """)
            for car in vehicles {
                q.reset()
                let id = car.id
                try q.text(id, 1)
                try q.text(car.fin ?? id, 2)
                while try q.step() {
                    let branch: StatusEvent.Branch
                    switch q.string(0) {
                    case "Tipada": branch = .typed
                    case "VEP": branch = .vep
                    default: continue
                    }
                    let key = q.string(1)
                    // Use the latest series when the unit or identifier has changed.
                    let present = branch == .typed ? result.data.statusByVehicle[id]?[key]
                                                  : result.data.vepByVehicle?[id]?[key]
                    guard present == nil else { continue }
                    let data = Data(bytes: sqlite3_column_blob(q.stmt, 3), count: Int(sqlite3_column_bytes(q.stmt, 3)))
                    guard let value = try? decoder.decode(JSONValue.self, from: data) else { continue }
                    if branch == .typed {
                        result.data.statusByVehicle[id, default: [:]][key] = value
                    } else {
                        if result.data.vepByVehicle == nil { result.data.vepByVehicle = [:] }
                        result.data.vepByVehicle?[id, default: [:]][key] = value
                    }
                    let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 2))
                    let previous = result.receipts[id]?[branch]
                    if previous == nil || previous?.timestamp == timestamp {
                        let measuredAt = [previous?.measuredAt, Reading(value, key: key).observedAt].compactMap { $0 }.max()
                        result.receipts[id, default: [:]][branch] = .init(fromQuery: false, timestamp: timestamp, measuredAt: measuredAt)
                    }
                }
            }
            return result
        }
    }

    // Group by branch and key so a change of unit does not count as a new signal.
    func summary(for identifiers: [String: [String]]) async throws -> [String: HistorySummary] {
        guard !identifiers.isEmpty else { return [:] }
        return try await read { db in
            var result: [String: HistorySummary] = [:]
            for (id, keys) in identifiers where !keys.isEmpty {
                let parameters = Array(repeating: "?", count: keys.count).joined(separator: ",")
                let q = try SQLiteQuery(db, """
                    SELECT COUNT(*), SUM(total), MIN(inicio), MAX(fin) FROM (
                        SELECT COUNT(*) AS total, MIN(m.tiempo) AS inicio, MAX(m.tiempo) AS fin
                        FROM series s JOIN muestras m ON m.serie = s.id
                        WHERE s.vehiculo IN (\(parameters)) GROUP BY s.rama, s.clave
                    )
                    """)
                for (i, key) in keys.enumerated() { try q.text(key, Int32(i + 1)) }
                try q.step()
                let count = sqlite3_column_int64(q.stmt, 1)
                guard count > 0 else { continue }
                result[id] = HistorySummary(signals: Int(sqlite3_column_int64(q.stmt, 0)), readings: count,
                    first: Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 2)),
                    last: Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 3)))
            }
            return result
        }
    }

    func signals(for vehicle: String) async throws -> [HistorySignal] {
        try await read { db in
            let q = try SQLiteQuery(db, "SELECT id,clave,rama,unidad FROM series WHERE vehiculo=? ORDER BY clave,rama,unidad")
            try q.text(vehicle, 1)
            var array: [HistorySignal] = []
            while try q.step() {
                array.append(.init(id: sqlite3_column_int64(q.stmt, 0), key: q.string(1), branch: q.string(2), unitSymbol: q.string(3)))
            }
            return array
        }
    }

    func loadPeriod(_ seriesData: HistorySignal, range: ClosedRange<Date>?, changeLimit: Int = 30,
                    receivedOnly: Bool = false) async throws -> HistoryPeriod {
        try await read { db in
            let domain: ClosedRange<Date>
            if let range { domain = range }
            else {
                let q = try SQLiteQuery(db, """
                    SELECT (SELECT MIN(tiempo) FROM muestras WHERE serie=?),(SELECT MAX(tiempo) FROM muestras WHERE serie=?)
                    """)
                try q.integer(seriesData.id, 1)
                try q.integer(seriesData.id, 2)
                try q.step()
                domain = Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 0))...Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 1))
            }
            func query(_ sql: String) throws -> SQLiteQuery {
                let q = try SQLiteQuery(db, sql)
                try q.integer(seriesData.id, 1)
                try q.real(domain.lowerBound.timeIntervalSince1970, 2)
                try q.real(domain.upperBound.timeIntervalSince1970, 3)
                return q
            }
            let decoder = JSONDecoder()
            func value(in q: SQLiteQuery, column: Int32) throws -> JSONValue {
                let data = Data(bytes: sqlite3_column_blob(q.stmt, column), count: Int(sqlite3_column_bytes(q.stmt, column)))
                return try decoder.decode(JSONValue.self, from: data)
            }
            let kind = Schema.catalog[seriesData.key]
            func received(_ value: JSONValue) -> Bool {
                SignalRow(key: seriesData.key, kind: kind, branch: seriesData.branch, value: value).received
            }
            let condition = "FROM muestras WHERE serie=? AND tiempo BETWEEN ? AND ?"
            let columns = receivedOnly ? "id,tiempo,numero,tramo,valor" : "id,tiempo,numero,tramo"
            let q = try query("SELECT " + columns + " " + condition + " AND numero IS NOT NULL ORDER BY tiempo,id")
            // Keep the minimum, maximum, first and last values per interval to preserve short spikes.
            var points: [HistoryPoint] = []
            var count = 0
            let width = max(domain.upperBound.timeIntervalSince(domain.lowerBound) / 200, 0.001)
            var bucket = -1
            var firstValue: HistoryPoint?, minimum: HistoryPoint?, maximum: HistoryPoint?, lastValue: HistoryPoint?
            func closeBucket() {
                var ids = Set<Int64>()
                let extremes = [firstValue, minimum, maximum, lastValue].compactMap { $0 }.filter { ids.insert($0.id).inserted }
                points += extremes.sorted { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
            }
            while try q.step() {
                if receivedOnly, !received(try value(in: q, column: 4)) { continue }
                let point = HistoryPoint(id: sqlite3_column_int64(q.stmt, 0),
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(q.stmt, 1)),
                    value: sqlite3_column_double(q.stmt, 2), segment: q.string(3))
                count += 1
                let index = Int(point.timestamp.timeIntervalSince(domain.lowerBound) / width)
                if index != bucket {
                    closeBucket()
                    firstValue = point; minimum = point; maximum = point; bucket = index
                }
                if let m = minimum, point.value < m.value { minimum = point }
                if let m = maximum, point.value > m.value { maximum = point }
                lastValue = point
            }
            closeBucket()
            let rows = try query("SELECT id,tiempo,valor " + condition + " ORDER BY tiempo DESC,id DESC")
            var changes: [HistoryChange] = []
            var hasMore = false
            while try rows.step() {
                let sample = try value(in: rows, column: 2)
                if receivedOnly, !received(sample) { continue }
                if changes.count == changeLimit { hasMore = true; break }
                changes.append(.init(id: sqlite3_column_int64(rows.stmt, 0),
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(rows.stmt, 1)),
                    value: sample))
            }
            return HistoryPeriod(domain: domain, points: points, numericCount: count, changes: changes, hasMoreChanges: hasMore)
        }
    }
}

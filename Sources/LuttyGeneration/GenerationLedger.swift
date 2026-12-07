import Foundation
import SQLite3
import LuttyCore
import LuttyFoundation

struct StoredGenerationJob: Codable {
    var job: GenerationJob
    let destination: URL
    var pollURL: URL?
    var generationID: String?
    var stagedExtension: String?
    /// Authenticates the publication receipt against this job's trusted local ledger.
    var publicationKey: Data?
}

/// Accessed by one GenerationService actor. SQLite arbitrates concurrent app and CLI processes.
final class GenerationLedger {
    private let connection: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw GenerationError.storage
        }
        connection = opened
        sqlite3_busy_timeout(connection, 10_000)
        try execute("""
            CREATE TABLE IF NOT EXISTS jobs (
                id TEXT PRIMARY KEY,
                created REAL NOT NULL,
                reserving INTEGER NOT NULL,
                record BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS jobs_created ON jobs(created);
            CREATE INDEX IF NOT EXISTS jobs_reserving ON jobs(reserving) WHERE reserving = 1;
            CREATE TABLE IF NOT EXISTS settings (slot INTEGER PRIMARY KEY CHECK (slot = 1), record BLOB NOT NULL);
            """)
    }

    deinit { sqlite3_close(connection) }

    func jobs() throws -> [StoredGenerationJob] {
        try query("SELECT record FROM jobs ORDER BY created DESC")
    }

    func read(_ id: UUID) throws -> StoredGenerationJob {
        let rows = try query("SELECT record FROM jobs WHERE id = ?") { try bind(id.uuidString, to: $0, at: 1) }
        guard let row = rows.first else { throw GenerationError.missingJob }
        return row
    }

    func budget() throws -> GenerationBudget {
        try withStatement("SELECT record FROM settings WHERE slot = 1") { statement in
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return .init()
            case SQLITE_ROW: return try decode(GenerationBudget.self, in: statement)
            default: throw GenerationError.storage
            }
        }
    }

    func setBudget(_ budget: GenerationBudget) throws {
        try Self.validate(budget)
        try withStatement("INSERT INTO settings VALUES (1, ?) ON CONFLICT(slot) DO UPDATE SET record = excluded.record") {
            try bind(budget, to: $0, at: 1)
            try done($0)
        }
    }

    func updateBudget(_ change: (inout GenerationBudget) -> Void) throws -> GenerationBudget {
        try transaction {
            var updated = try budget()
            change(&updated)
            try setBudget(updated)
            return updated
        }
    }

    /// Total committed and reserved spend within the rolling `periodDays` window ending at `referenceDate`.
    func periodSpendUSD(periodDays: Int, referenceDate: Date = Date()) throws -> Decimal {
        let clampedDays = max(1, periodDays)
        let cutoff = referenceDate.timeIntervalSince1970 - Double(clampedDays) * 86_400
        let rows = try query("SELECT record FROM jobs WHERE reserving = 1 OR created >= ?") {
            guard sqlite3_bind_double($0, 1, cutoff) == SQLITE_OK else { throw GenerationError.storage }
        }
        return rows.reduce(Decimal.zero) { $0 + ($1.job.actualUSD ?? $1.job.reservedUSD) }
    }

    func reserve(_ record: StoredGenerationJob, narrowedBy local: GenerationBudget) throws {
        try Self.validate(local)
        try transaction {
            let stored = try budget()
            for limit in [stored, local] {
                let reserved = record.job.reservedUSD
                if let perJob = limit.perJobUSD, reserved > perJob { throw GenerationError.budgetExceeded }
                guard let period = limit.periodUSD else { continue }
                let cutoff = record.job.createdAt.timeIntervalSince1970 - Double(limit.periodDays) * 86_400
                let rows = try query("SELECT record FROM jobs WHERE reserving = 1 OR created >= ?") {
                    guard sqlite3_bind_double($0, 1, cutoff) == SQLITE_OK else { throw GenerationError.storage }
                }
                let committed = rows.reduce(Decimal.zero) { $0 + ($1.job.actualUSD ?? $1.job.reservedUSD) }
                guard committed + reserved <= period else { throw GenerationError.budgetExceeded }
            }
            try withStatement("INSERT INTO jobs VALUES (?, ?, ?, ?)") { statement in
                try bind(record.job.id.uuidString, to: statement, at: 1)
                guard sqlite3_bind_double(statement, 2, record.job.createdAt.timeIntervalSince1970) == SQLITE_OK else {
                    throw GenerationError.storage
                }
                try bind(record, to: statement, startingAt: 3)
                try done(statement)
            }
        }
    }

    @discardableResult
    func update(_ id: UUID, _ change: (inout StoredGenerationJob) throws -> Void) throws -> StoredGenerationJob {
        try transaction {
            var record = try read(id)
            try change(&record)
            try withStatement("UPDATE jobs SET reserving = ?, record = ? WHERE id = ?") { statement in
                try bind(record, to: statement, startingAt: 1)
                try bind(id.uuidString, to: statement, at: 3)
                try done(statement)
            }
            return record
        }
    }

    private func bind(_ value: StoredGenerationJob, to statement: OpaquePointer, startingAt index: Int32) throws {
        guard sqlite3_bind_int(statement, index, value.job.reservedUSD > 0 ? 1 : 0) == SQLITE_OK else {
            throw GenerationError.storage
        }
        try bind(value, to: statement, at: index + 1)
    }

    private func bind(_ value: String, to statement: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(statement, index, value, -1, transient) == SQLITE_OK else {
            throw GenerationError.storage
        }
    }

    private func bind<T: Encodable>(_ value: T, to statement: OpaquePointer, at index: Int32) throws {
        let data = try JSONEncoder().encode(value)
        let status = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), transient) }
        guard status == SQLITE_OK else { throw GenerationError.storage }
    }

    private func decode<T: Decodable>(_ type: T.Type, in statement: OpaquePointer) throws -> T {
        guard let bytes = sqlite3_column_blob(statement, 0) else { throw GenerationError.storage }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw GenerationError.storage }
    }

    private func query(_ sql: String, bind: (OpaquePointer) throws -> Void = { _ in }) throws -> [StoredGenerationJob] {
        try withStatement(sql) { statement in
            try bind(statement)
            var rows: [StoredGenerationJob] = []
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW {
                rows.append(try decode(StoredGenerationJob.self, in: statement))
                result = sqlite3_step(statement)
            }
            guard result == SQLITE_DONE else { throw GenerationError.storage }
            return rows
        }
    }

    private func withStatement<T>(_ sql: String, _ handler: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
            throw GenerationError.storage
        }
        defer { sqlite3_finalize(prepared) }
        return try handler(prepared)
    }

    private func transaction<T>(_ operation: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw GenerationError.storage }
    }

    private func done(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw GenerationError.storage }
    }

    private static func validate(_ budget: GenerationBudget) throws {
        let values = [budget.perJobUSD, budget.periodUSD].compactMap { $0 }
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 100_000 }),
              (1 ... 366).contains(budget.periodDays) else {
            throw GenerationError.invalidRequest("Enter valid USD caps and a budget period from 1 to 366 days.")
        }
    }
}

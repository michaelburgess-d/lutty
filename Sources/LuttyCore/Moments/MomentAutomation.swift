import CoreMedia
import Foundation

package struct MomentAutomation: Codable, Sendable {
    private enum Field: String, Codable, CaseIterable, Sendable {
        case range, state, label
    }

    private enum Operation: Codable, Sendable {
        case add(Moment)
        case set(Moment, Set<Field>)
        case remove(UUID)

        private enum Kind: String, Codable {
            case add, set, remove
        }

        var id: UUID {
            switch self {
            case let .add(moment), let .set(moment, _): moment.id
            case let .remove(id): id
            }
        }

        var requiresSourceDuration: Bool {
            switch self {
            case .add: true
            case let .set(_, fields): fields.contains(.range)
            case .remove: false
            }
        }

        package init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: Key.self)
            let kind = try object.decode(Kind.self, forKey: .kind)
            let id = try object.decode(UUID.self, forKey: .id)
            let keys = Set(object.allKeys)
            let expected: Set<Key> = switch kind {
            case .add: [.kind, .id, .moment]
            case .set: [.kind, .id, .moment, .fields]
            case .remove: [.kind, .id]
            }
            guard keys == expected else {
                throw Self.invalid(decoder, "Unexpected keys for a moment operation.")
            }
            if kind == .remove {
                self = .remove(id)
                return
            }
            let moment = try object.decode(Moment.self, forKey: .moment)
            guard moment.id == id, moment.state != .suggested else {
                throw Self.invalid(decoder, "A moment operation needs a committed moment with the recorded identifier.")
            }
            if kind == .add {
                self = .add(moment)
            } else {
                let fields = try object.decode([Field].self, forKey: .fields)
                let unique = Set(fields)
                guard !fields.isEmpty, fields.count == unique.count else {
                    throw Self.invalid(decoder, "A moment set operation needs distinct changed fields.")
                }
                self = .set(moment, unique)
            }
        }

        package func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: Key.self)
            try object.encode(id, forKey: .id)
            switch self {
            case let .add(moment):
                try object.encode(Kind.add, forKey: .kind)
                try object.encode(moment, forKey: .moment)
            case let .set(moment, fields):
                try object.encode(Kind.set, forKey: .kind)
                try object.encode(moment, forKey: .moment)
                try object.encode(Field.allCases.filter(fields.contains), forKey: .fields)
            case .remove:
                try object.encode(Kind.remove, forKey: .kind)
            }
        }

        private static func invalid(_ decoder: Decoder, _ description: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: description))
        }
    }

    private struct Key: CodingKey, Hashable, Sendable {
        static let operations = Self(stringValue: "operations")
        static let kind = Self(stringValue: "kind")
        static let id = Self(stringValue: "id")
        static let fields = Self(stringValue: "fields")
        static let moment = Self(stringValue: "moment")

        let stringValue: String
        var intValue: Int? { nil }

        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private let operations: [Operation]

    private init(operations: [Operation]) { self.operations = operations }

    package init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: Key.self)
        let operations = try object.decode([Operation].self, forKey: .operations)
        guard object.allKeys == [.operations], !operations.isEmpty,
              Set(operations.map(\.id)).count == operations.count else {
            throw DecodingError.dataCorruptedError(forKey: .operations, in: object,
                                                   debugDescription: "A moment change needs operations with distinct identifiers.")
        }
        self.operations = operations
    }

    package func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: Key.self)
        try object.encode(operations, forKey: .operations)
    }

    package var requiresSourceDuration: Bool { operations.contains(where: \.requiresSourceDuration) }

    package static func capture(before: ClipMoments, after: ClipMoments) -> Self? {
        guard before != after else { return nil }
        let previous = Dictionary(uniqueKeysWithValues: before.moments.map { ($0.id, $0) })
        let nextIDs = Set(after.moments.map(\.id))
        var operations: [Operation] = after.moments.compactMap { update in
            guard let earlier = previous[update.id] else { return .add(update) }
            var fields: Set<Field> = []
            if earlier.sourceStart != update.sourceStart || earlier.sourceEnd != update.sourceEnd {
                fields.insert(.range)
            }
            if earlier.state != update.state { fields.insert(.state) }
            if earlier.label != update.label { fields.insert(.label) }
            return fields.isEmpty ? nil : .set(update, fields)
        }
        operations += before.moments.filter { !nextIDs.contains($0.id) }.map { .remove($0.id) }
        return operations.isEmpty ? nil : Self(operations: operations)
    }

    package func apply(to moments: inout ClipMoments, timeline: TimelineEdits, sourceDuration: CMTime?) throws -> Int {
        func clipped(_ moment: Moment) throws -> Moment {
            guard let sourceDuration else {
                throw LuttyError.message("The clip's exact source duration is needed to replay its moment ranges.")
            }
            return try moment.clippedToVisibleFootage(timeline: timeline, sourceDuration: sourceDuration)
        }

        var skipped = 0
        for operation in operations {
            try Task.checkCancellation()
            switch operation {
            case let .add(moment):
                guard !moments.moments.contains(where: { $0.id == moment.id }) else {
                    skipped += 1
                    continue
                }
                try moments.upsert(clipped(moment))
            case let .set(recorded, fields):
                guard var updated = moments.moments.first(where: { $0.id == recorded.id }) else {
                    skipped += 1
                    continue
                }
                if fields.contains(.range) {
                    updated = try Moment(id: updated.id, sourceTime: updated.sourceTime,
                                         sourceStart: recorded.sourceStart, sourceEnd: recorded.sourceEnd,
                                         origin: updated.origin, score: updated.score, reasons: updated.reasons,
                                         state: updated.state, label: updated.label)
                    updated = try clipped(updated)
                }
                if fields.contains(.state) { updated.state = recorded.state }
                if fields.contains(.label) { updated.label = recorded.label }
                try moments.upsert(updated)
            case let .remove(id):
                if moments.remove(id: id) == nil { skipped += 1 }
            }
        }
        return skipped
    }
}

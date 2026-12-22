import Foundation

/// Encoded JSON split around one array, so the array can be rebuilt from elements that are already encoded.
package struct JSONArrayFrame: Sendable {
    private let head: Data
    private let tail: Data

    /// `encoded` holds the array as the value of `key`, with one flat object in it that contains `marker` and no
    /// brackets. Returns nil if it has any other shape.
    package init?(_ encoded: Data, key: String, marker: String) {
        guard let found = encoded.range(of: Data(marker.utf8)),
              let opening = encoded[..<found.lowerBound].lastIndex(of: UInt8(ascii: "[")),
              let closing = encoded[found.upperBound...].firstIndex(of: UInt8(ascii: "]")) else { return nil }
        let name = Data("\"\(key)\":[".utf8)
        guard encoded[...opening].suffix(name.count) == name else { return nil }
        head = Data(encoded[...opening])
        tail = Data(encoded[closing...])
    }

    package func filled(with elements: [Data]) -> Data {
        var data = Data(capacity: head.count + tail.count + elements.reduce(0) { $0 + $1.count + 1 })
        data.append(head)
        for (index, element) in elements.enumerated() {
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(element)
        }
        data.append(tail)
        return data
    }
}

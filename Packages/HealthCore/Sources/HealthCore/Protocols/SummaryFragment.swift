import Foundation

public enum MetricValue: Codable, Equatable, Hashable, Sendable {
    case int(Int)
    case double(Double)
    case string(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Int.self) { self = .int(v); return }
        if let v = try? c.decode(Double.self) { self = .double(v); return }
        if let v = try? c.decode(String.self) { self = .string(v); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "MetricValue: unsupported type")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        }
    }
}

public struct SummaryFragment: Codable, Equatable, Hashable, Sendable {
    public var metrics: [String: MetricValue]
    public var unit: String?
    public var sourceTotals: [SourceTotal]?

    public init(metrics: [String: MetricValue] = [:], unit: String? = nil, sourceTotals: [SourceTotal]? = nil) {
        self.metrics = metrics
        self.unit = unit
        self.sourceTotals = sourceTotals
    }
}

public struct SourceTotal: Codable, Equatable, Hashable, Sendable {
    public var sourceName: String
    public var sourceBundleID: String
    public var total: Double

    public init(sourceName: String, sourceBundleID: String, total: Double) {
        self.sourceName = sourceName
        self.sourceBundleID = sourceBundleID
        self.total = total
    }

    public static let bySourceSuffix = ".by_source"

    public static func bySourceCategoryID(for categoryID: String) -> String {
        categoryID + bySourceSuffix
    }

    public static func totals(from samples: [any SampleDTO], categoryID: String) -> [SourceTotal]? {
        let bySourceID = bySourceCategoryID(for: categoryID)
        let totals = samples.compactMap { sample -> SourceTotal? in
            guard sample.categoryID == bySourceID, let quantity = sample as? QuantitySampleDTO else { return nil }
            return SourceTotal(sourceName: quantity.sourceName, sourceBundleID: quantity.sourceBundleID, total: quantity.value)
        }
        return totals.isEmpty ? nil : totals
    }
}

public struct RankedSourceTotals: Equatable, Sendable {
    public static let limit = 20

    public let sources: [SourceTotal]
    public let omittedSources: Int

    public var isEmpty: Bool { sources.isEmpty }

    public init(_ totals: [SourceTotal], limit: Int = RankedSourceTotals.limit) {
        let rounded = totals.compactMap { entry -> SourceTotal? in
            guard entry.total.isFinite else { return nil }
            let value = entry.total.rounded()
            guard value != 0, Int(exactly: value) != nil else { return nil }
            return SourceTotal(sourceName: entry.sourceName, sourceBundleID: entry.sourceBundleID, total: value)
        }
        let ordered = rounded.sorted { lhs, rhs in
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            if lhs.sourceBundleID != rhs.sourceBundleID { return lhs.sourceBundleID < rhs.sourceBundleID }
            return lhs.sourceName < rhs.sourceName
        }
        let kept = Array(ordered.prefix(max(limit, 0)))
        self.sources = kept
        self.omittedSources = ordered.count - kept.count
    }
}

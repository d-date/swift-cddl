import CBOR

/// A scalar as RFC 8949 §5.6.1 compares it, from an instance item or a schema literal: what map literal keys are
/// looked up by and synthetic items are interned by (design §6.1, §6.4.4).
///
/// Its equality and hash are those of its own fields, so comparing and hashing never call `CBORValue`'s `==`,
/// `hash` or `description`, which recurse.
enum ScalarKey: Hashable, Sendable {
  case integer(Int65)
  /// binary64 bits, with `-0.0` as `0.0` and a NaN keeping its sign and payload (erratum 8589 to RFC 8949). Make
  /// one with ``init(binary64:)``.
  case float(UInt64)
  /// The UTF-8 bytes, so that the key compares bytes, not `String`'s canonical equivalence.
  case text([UInt8])
  case bytes([UInt8])
  /// 0...255, with `false`, `true`, `null` and `undefined` as 20...23.
  case simple(UInt8)

  /// The float with binary64 bit pattern `bits`, `-0.0` taken as `0.0`.
  init(binary64 bits: UInt64) {
    self = .float(bits == 1 << 63 ? 0 : bits)
  }

  /// The key of a scalar; `nil` for an array, a map, a tag or a `.raw` item.
  init?(_ value: CBORValue) {
    switch value {
    case .unsigned(let value): self = .integer(Int65(negative: false, argument: value))
    case .negative(let value): self = .integer(Int65(negative: true, argument: value))
    case .bytes(let value): self = .bytes(Array(value))
    case .text(let value): self = .text(Array(value.utf8))
    case .simple(let value): self = .simple(value.rawValue)
    case .bool(let value): self = .simple(value ? 21 : 20)
    case .null: self = .simple(22)
    case .undefined: self = .simple(23)
    case .float(let value): self.init(binary64: binary64Bits(of: value))
    case .double(let value): self.init(binary64: value.bitPattern)
    case .array, .map, .tagged, .raw: return nil
    }
  }
}

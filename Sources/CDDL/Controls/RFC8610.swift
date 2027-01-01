// The controls of RFC 8610 §3.8 that 0.1 has: all but `.regexp` (design §6.9).

extension Machine {
  /// `target .op controller` against the frame's item: the target first, then the operator, whose "does not match"
  /// is a failed match, not an error (design §6.9).
  ///
  /// pc 1 has matched the target; pc 2 returns what the controller gave; pc 3 has matched the number of a set bit,
  /// whose synthetic item is `i`; pc 4 has matched the controller that `.ne` and `.default` exclude; pc 5 has
  /// matched a string's length.
  mutating func stepControl(_ f: inout Frame, _ control: Control, _ result: Int32) throws(CDDLValidationError) -> Step {
    let item = f.item
    switch f.pc {
    case 0:
      f.pc = 1
      return call(.type, control.target, item, from: f)
    case 1:
      guard result == 1 else { return .done(0) }
    case 2:
      return .done(result)
    case 3:
      guard result == 1 else { return fail(item, f, "has a bit set whose number is not in the controller") }
      guard case .uint(let bit) = arena.kind[Int(f.i)] else { preconditionFailure("A bit number is a uint") }
      return try nextBit(&f, control, from: bit + 1)
    case 4:
      return result == 1 ? fail(item, f, "is the value the controller excludes") : .done(1)
    default:
      return result == 1 ? .done(1) : fail(item, f, "has a size not in the controller")
    }

    switch control.op {
    case .size:
      // RFC 8610 §3.8.1: the bytes of a string, or `uint .size N` as 0...256^N.
      let length: Int
      switch (arena.kind[Int(item)], arena.value[Int(item)]) {
      case (_, .bytes(let bytes)): length = bytes.count
      case (_, .text(let text)): length = text.utf8.count
      case (.uint(let value), _):
        let fits = fitsSize(value, try resolved(control.controller))
        return fits ? .done(1) : fail(item, f, "needs more bytes than the controller allows")
      default: return fail(item, f, "is neither a string nor an unsigned integer, which .size needs")
      }
      f.pc = 5
      return call(.type, control.controller, try synthetic(UInt64(length), from: item), from: f)
    case .bits:
      // RFC 8610 §3.8.2: each set bit's number must match the controller. Finding them scans the bytes once.
      switch (arena.kind[Int(item)], arena.value[Int(item)]) {
      case (_, .bytes(let bytes)): try budget.charge(bytes: bytes.count)
      case (.uint, _): break
      default: return fail(item, f, "is neither a byte string nor an unsigned integer, which .bits needs")
      }
      f.pc = 3
      return try nextBit(&f, control, from: 0)
    case .cbor, .cborseq:
      // RFC 8610 §3.8.4: bytes that are not one data item (or a sequence) do not match (design §7).
      guard let payload = try payload(of: item, asSequence: control.op == .cborseq) else {
        return fail(item, f, control.op == .cbor ? "is not a byte string of one CBOR data item" : "is not a byte string of a CBOR sequence")
      }
      f.pc = 2
      return call(.type, control.controller, payload, from: f)
    case .and, .within:
      // RFC 8610 §3.8.5: no static subset check for `.within`.
      f.pc = 2
      return call(.type, control.controller, item, from: f)
    case .lt, .le, .gt, .ge:
      guard let constant = program.literal(of: try resolved(control.controller)), let order = compare(item, constant) else {
        return fail(item, f, "is not a number that compares with the controller")
      }
      let holds: Bool
      switch control.op {
      case .lt: holds = order < 0
      case .le: holds = order <= 0
      case .gt: holds = order > 0
      default: holds = order >= 0
      }
      return holds ? .done(1) : fail(item, f, "is not in the order the controller sets")
    case .eq, .ne, .default:
      // `.default` validates as `.ne` (RFC 8610 §3.8.6, Q5).
      let equality = control.op == .eq
      guard let constant = program.literal(of: try resolved(control.controller)) else {
        // Not one scalar constant: membership, `.eq` as `.and`, `.ne` as the target without the controller.
        f.pc = equality ? 2 : 4
        return call(.type, control.controller, item, from: f)
      }
      let equal = try self.equal(item, constant)
      if equal == equality { return .done(1) }
      return fail(item, f, equality ? "is not the value of the controller" : "is the value the controller excludes")
    }
  }

  /// Matches the number of the next bit set in the frame's item, from bit `start`, against the controller, with its
  /// synthetic item in `f.i`; matches when no bit is left. A bit of a byte string is `str[n >> 3] & (1 << (n & 7))`,
  /// of an unsigned integer `v & (1 << n)`. Bit numbers are `UInt64`: a byte string may have more bits than `Int32`
  /// or a 32-bit `Int` holds (design §6.13).
  private mutating func nextBit(_ f: inout Frame, _ control: Control, from start: UInt64) throws(CDDLValidationError) -> Step {
    let item = f.item
    var bit: UInt64?
    switch (arena.kind[Int(item)], arena.value[Int(item)]) {
    case (_, .bytes(let bytes)):
      // `start` is at most one past the last bit, so its byte fits `Int`.
      var byte = Int(start >> 3)
      var mask = UInt8(truncatingIfNeeded: 0xFF << (start & 7))
      while byte < bytes.count, bit == nil {
        let set = bytes[bytes.startIndex + byte] & mask
        if set != 0 { bit = UInt64(byte) << 3 + UInt64(set.trailingZeroBitCount) }
        byte += 1
        mask = 0xFF
      }
    case (.uint(let value), _):
      if start < 64, value >> start != 0 { bit = start + UInt64((value >> start).trailingZeroBitCount) }
    default:
      preconditionFailure(".bits has checked the target")
    }
    guard let bit else { return .done(1) }
    f.i = try synthetic(bit, from: item)
    return call(.type, control.controller, f.i, from: f)
  }

  /// Whether `uint .size controller` holds `value`, that is `value < 256^N` for some N of `controller`, the resolved
  /// controller, which lowering has folded to an integer set (design §5.6). N ≥ 8 holds every unsigned integer.
  private func fitsSize(_ value: UInt64, _ controller: TypeNode) -> Bool {
    guard case .integers(let sizes) = controller, let largest = sizes.ranges.last?.upperBound else { return false }
    // 0 is below every power of 256; any other value needs N of at least its length in bytes.
    let bytes = value == 0 ? Int65.min : Int65(Int64((UInt64.bitWidth - value.leadingZeroBitCount + 7) / 8))
    return largest >= bytes
  }

  /// How the number `item` compares with the numeric constant `constant`, exactly and without rounding (design
  /// §6.9, §6.11): negative, zero or positive; `nil` when either is not a number or is NaN. A bignum is a tag, not a
  /// number, in 0.1 (design §6.11.1).
  private func compare(_ item: ItemID, _ constant: ScalarKey) -> Int? {
    let integer: Int65
    switch arena.kind[Int(item)] {
    case .uint(let argument): integer = Int65(negative: false, argument: argument)
    case .nint(let argument): integer = Int65(negative: true, argument: argument)
    case .float(let bits):
      let value = Double(bitPattern: bits)
      switch constant {
      case .integer(let other): return other.compare(value).map { -$0 }
      case .float(let other):
        let other = Double(bitPattern: other)
        guard !value.isNaN, !other.isNaN else { return nil }
        return value < other ? -1 : value > other ? 1 : 0
      default: return nil
      }
    default: return nil
    }
    switch constant {
    case .integer(let other): return integer < other ? -1 : other < integer ? 1 : 0
    case .float(let other): return integer.compare(Double(bitPattern: other))
    default: return nil
    }
  }

  /// Whether `item` equals the scalar constant `constant` (RFC 8610 §3.8.6): numbers by value, whether integer or
  /// float, everything else by RFC 8949 §5.6.1.
  private mutating func equal(_ item: ItemID, _ constant: ScalarKey) throws(CDDLValidationError) -> Bool {
    switch constant {
    case .integer, .float: return compare(item, constant) == 0
    default: return try arena.scalarKey(item, budget: &budget) == constant
    }
  }
}

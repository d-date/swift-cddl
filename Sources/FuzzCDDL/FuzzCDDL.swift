import CBOR
import CDDL

// The only file of this target: with a second one, the normal build fails to link (design §4.1). The schema texts
// and invariants live in the CDDL module, under Fuzzing/.

#if FUZZING_BUILD_MODE_UNSAFE_FOR_PRODUCTION
  @c(LLVMFuzzerTestOneInput)
#endif
public func fuzzCDDL(_ data: UnsafePointer<UInt8>, _ size: Int) -> CInt {
  let input = UnsafeRawBufferPointer(start: data, count: size)
  guard let mode = input.first else { return 0 }
  let rest = UnsafeRawBufferPointer(rebasing: input.dropFirst())
  // Design §10.5 numbers the modes from 1: a first byte of 0 modulo 5 is mode 1.
  switch mode % 5 {
  case 0: fuzzSchemaAndInstance(rest)
  case 1: fuzzFixedSchema(rest)
  case 2: fuzzControl("regexp", rest)
  case 3: fuzzControl("abnf", rest)
  default: fuzzExpanded(rest)
  }
  return 0
}

/// Mode 1: a schema text, a `0x00`, and the encoded instance, validated against the root.
private func fuzzSchemaAndInstance(_ input: UnsafeRawBufferPointer) {
  let split = input.firstIndex(of: 0) ?? input.endIndex
  let text = String(decoding: input[..<split], as: UTF8.self)
  guard let schema = fuzzSchema([CDDLSource(name: "fuzz.cddl", text: text)]) else { return }
  let instance = UnsafeRawBufferPointer(rebasing: input[min(split + 1, input.endIndex)...])
  fuzzValidation(schema, cbor: instance, rule: nil)
}

/// Read once, on first use.
private let fixedSchema = fuzzSchema(fuzzFixedSources)

/// Mode 2: a byte that picks the rule, and an encoded instance of COSE, CWT or RFC 8610 Appendix H.
private func fuzzFixedSchema(_ input: UnsafeRawBufferPointer) {
  guard let schema = fixedSchema, let pick = input.first else { return }
  let rule = fuzzFixedRules[Int(pick) % fuzzFixedRules.count]
  fuzzValidation(schema, cbor: UnsafeRawBufferPointer(rebasing: input.dropFirst()), rule: rule)
}

/// Modes 3 and 4: the input as the controller of `.regexp` or `.abnf`, matched against fixed texts.
private func fuzzControl(_ control: String, _ input: UnsafeRawBufferPointer) {
  let controller = cddlTextLiteral(String(decoding: input, as: UTF8.self))
  guard let schema = fuzzSchema([CDDLSource(name: "fuzz.cddl", text: "t = tstr .\(control) \(controller)")]) else {
    return
  }
  for target in fuzzControlTargets {
    fuzzValidation(schema, value: .text(target), rule: nil)
  }
}

/// Mode 5: large schemas and instances grown from a small input.
private func fuzzExpanded(_ input: UnsafeRawBufferPointer) {
  let (text, instance) = fuzzExpansion(input)
  guard let schema = fuzzSchema([CDDLSource(name: "fuzz.cddl", text: text)]) else { return }
  fuzzValidation(schema, value: instance, rule: nil)
}

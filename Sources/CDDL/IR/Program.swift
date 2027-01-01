// TODO(0.1): replace with the IR of design §5.7. `root` is the one field of it that the API reads already.

/// The compiled schema (design §5.7).
struct Program: Sendable {
  var root: String?
}

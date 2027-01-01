# swift-cddl

A pure-Swift validator for [CDDL](https://www.rfc-editor.org/rfc/rfc8610) schemas (RFC 8610, as updated by
[RFC 9682](https://www.rfc-editor.org/rfc/rfc9682)), under development, meant to check CBOR values from
[swift-cbor](https://github.com/d-date/swift-cbor).

## Status

Under development, with no release yet. The public API may change before 1.0. The schema engine is not built
yet, so every schema currently fails to load with an `unsupported` diagnostic.

## Requirements

Swift 6.4 tools.

## License

MIT; see [LICENSE](LICENSE). The CDDL library and the tests carry IETF Code Components, such as the RFC 8610
prelude, which are under the Revised BSD License: [NOTICE](NOTICE) lists them, with the notice that a binary
including the library must reproduce.

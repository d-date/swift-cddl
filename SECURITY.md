# Security policy

## Supported versions

Security fixes ship in patch releases of the latest 0.x minor release. Earlier minor releases are not supported.

## Reporting a vulnerability

Report a vulnerability privately through [a GitHub security advisory](https://github.com/d-date/swift-cddl/security/advisories/new). Do not open a public issue for it.

## Scope

swift-cddl reads schemas and validates instances, and an attacker may have written either one. These are in scope:

- A crash, a hang, or unbounded time, memory or stack use while reading a malicious schema or validating a malicious instance.
- Work past a documented bound without a `limitExceeded` error, including memory past the bound that `CDDLValidationOptions` documents.
- ReDoS through `.regexp`, `.abnf` or `.abnfb`.
- Validation that accepts what RFC 8610, RFC 9165, RFC 9682 or RFC 9741 rejects, other than a difference the documentation lists. Accepting too much is a security bug; rejecting too much is an ordinary bug.

A flaw in swift-cbor itself belongs to that project.

Treat a CDDL schema with the same care as source code, and know where it came from: where parts of a system use different CDDL tools, an attacker may write a schema that they read differently (RFC 9682 §4). Do not let the security of a system depend on a schema or this validator being correct without further defenses (RFC 8610 §5).

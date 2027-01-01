// The prelude is Figure 14 of RFC 8610 Appendix D, a Code Component of RFC 8610, used under the following notice
// (section 4.e of the IETF Trust Legal Provisions, https://trustee.ietf.org/license-info):
//
// Copyright (c) 2019 IETF Trust and the persons identified as the document authors. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without modification, are permitted provided that the
// following conditions are met:
//
// - Redistributions of source code must retain the above copyright notice, this list of conditions and the
//   following disclaimer.
//
// - Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the
//   following disclaimer in the documentation and/or other materials provided with the distribution.
//
// - Neither the name of Internet Society, IETF or IETF Trust, nor the names of specific contributors, may be used
//   to endorse or promote products derived from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
// INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
// SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
// WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE
// USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

/// RFC 8610 Figure 14, as it is (design §5.6): `tdate = #6.0(tstr)`, with no `.regexp`.
let preludeText = """
  any = #

  uint = #0
  nint = #1
  int = uint / nint

  bstr = #2
  bytes = bstr
  tstr = #3
  text = tstr

  tdate = #6.0(tstr)
  time = #6.1(number)
  number = int / float
  biguint = #6.2(bstr)
  bignint = #6.3(bstr)
  bigint = biguint / bignint
  integer = int / bigint
  unsigned = uint / biguint
  decfrac = #6.4([e10: int, m: integer])
  bigfloat = #6.5([e2: int, m: integer])
  eb64url = #6.21(any)
  eb64legacy = #6.22(any)
  eb16 = #6.23(any)
  encoded-cbor = #6.24(bstr)
  uri = #6.32(tstr)
  b64url = #6.33(tstr)
  b64legacy = #6.34(tstr)
  regexp = #6.35(tstr)
  mime-message = #6.36(tstr)
  cbor-any = #6.55799(any)

  float16 = #7.25
  float32 = #7.26
  float64 = #7.27
  float16-32 = float16 / float32
  float32-64 = float32 / float64
  float = float16-32 / float64

  false = #7.20
  true = #7.21
  bool = false / true
  nil = #7.22
  null = nil
  undefined = #7.23

  """

extension AST {
  /// The prelude, read once per process (design §5.6). It follows every specification (RFC 8610 Appendix D); its
  /// spans name the source "prelude", which reports never show.
  static let prelude = try! AST(parsing: [CDDLSource(name: "prelude", text: preludeText)])
}

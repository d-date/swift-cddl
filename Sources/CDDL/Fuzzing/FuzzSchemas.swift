// The fixed schemas of design §10.5, mode 2.
//
// The RFC 9052 text is a Code Component of RFC 9052, and the reputon text one of RFC 8610 Appendix H, used under
// the following notice (section 4.e of the IETF Trust Legal Provisions, https://trustee.ietf.org/license-info):
//
// Copyright (c) 2022 IETF Trust and the persons identified as the document authors. All rights reserved.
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

/// COSE and CWT, whose root is `start`, and the compact reputon example of RFC 8610 Appendix H.
package let fuzzFixedSources = [
  CDDLSource(
    name: "cwt.cddl",
    text: """
      ; Derived from RFC 8392 sections 3.1, 4 and 6 (the RFC has no CDDL of its own),
      ; with the RFC 9052 collected CDDL, without its start rule, as the next source.
      start = CWT_Tagged / COSE_Messages / Claims_Set / COSE_Key

      CWT_Tagged = #6.61(COSE_Tagged_Message)

      Claims_Set = {
        ? 1 => tstr,              ; iss, StringOrURI
        ? 2 => tstr,              ; sub, StringOrURI
        ? 3 => tstr / [* tstr],   ; aud, section 3.1.3 allows an array
        ? 4 => int / float,       ; exp, NumericDate
        ? 5 => int / float,       ; nbf
        ? 6 => int / float,       ; iat
        ? 7 => bstr,              ; cti
        * label => values
      }
      """
  ),
  CDDLSource(
    name: "rfc9052.cddl",
    text: """
      ; This is defined to make the tool quieter:
      Internal_Types = Sig_structure / Enc_structure / MAC_structure


      label = int / tstr
      values = any


      COSE_Messages = COSE_Untagged_Message / COSE_Tagged_Message

      COSE_Untagged_Message = COSE_Sign / COSE_Sign1 /
          COSE_Encrypt / COSE_Encrypt0 /
          COSE_Mac / COSE_Mac0

      COSE_Tagged_Message = COSE_Sign_Tagged / COSE_Sign1_Tagged /
          COSE_Encrypt_Tagged / COSE_Encrypt0_Tagged /
          COSE_Mac_Tagged / COSE_Mac0_Tagged


      Headers = (
          protected : empty_or_serialized_map,
          unprotected : header_map
      )

      header_map = {
          Generic_Headers,
          * label => values
      }

      empty_or_serialized_map = bstr .cbor header_map / bstr .size 0



      Generic_Headers = (
          ? 1 => int / tstr,  ; algorithm identifier
          ? 2 => [+label],    ; criticality
          ? 3 => tstr / int,  ; content type
          ? 4 => bstr,        ; key identifier
          ? ( 5 => bstr //    ; IV
              6 => bstr )     ; Partial IV
      )


      COSE_Sign_Tagged = #6.98(COSE_Sign)


      COSE_Sign = [
          Headers,
          payload : bstr / nil,
          signatures : [+ COSE_Signature]
      ]


      COSE_Signature =  [
          Headers,
          signature : bstr
      ]


      COSE_Sign1_Tagged = #6.18(COSE_Sign1)


      COSE_Sign1 = [
          Headers,
          payload : bstr / nil,
          signature : bstr
      ]


      Sig_structure = [
          context : "Signature" / "Signature1",
          body_protected : empty_or_serialized_map,
          ? sign_protected : empty_or_serialized_map,
          external_aad : bstr,
          payload : bstr
      ]


      COSE_Encrypt_Tagged = #6.96(COSE_Encrypt)


      COSE_Encrypt = [
          Headers,
          ciphertext : bstr / nil,
          recipients : [+COSE_recipient]
      ]


      COSE_recipient = [
          Headers,
          ciphertext : bstr / nil,
          ? recipients : [+COSE_recipient]
      ]


      COSE_Encrypt0_Tagged = #6.16(COSE_Encrypt0)


      COSE_Encrypt0 = [
          Headers,
          ciphertext : bstr / nil,
      ]


      Enc_structure = [
          context : "Encrypt" / "Encrypt0" / "Enc_Recipient" /
              "Mac_Recipient" / "Rec_Recipient",
          protected : empty_or_serialized_map,
          external_aad : bstr
      ]


      COSE_Mac_Tagged = #6.97(COSE_Mac)


      COSE_Mac = [
         Headers,
         payload : bstr / nil,
         tag : bstr,
         recipients : [+COSE_recipient]
      ]


      COSE_Mac0_Tagged = #6.17(COSE_Mac0)


      COSE_Mac0 = [
         Headers,
         payload : bstr / nil,
         tag : bstr,
      ]


      MAC_structure = [
           context : "MAC" / "MAC0",
           protected : empty_or_serialized_map,
           external_aad : bstr,
           payload : bstr
      ]


      COSE_Key = {
          1 => tstr / int,          ; kty
          ? 2 => bstr,              ; kid
          ? 3 => tstr / int,        ; alg
          ? 4 => [+ (tstr / int) ], ; key_ops
          ? 5 => bstr,              ; Base IV
          * label => values
      }

      COSE_KeySet = [+COSE_Key]
      """
  ),
  CDDLSource(
    name: "rfc8610-appendix-h.cddl",
    text: """
      reputation-object = {
        application: text
        reputons: [* reputon]
      }

      reputon = {
        rater: text
        assertion: text
        rated: text
        rating: float16
        ? confidence: float16
        ? normal-rating: float16
        ? sample-size: uint
        ? generated: uint
        ? expires: uint
        * text => any
      }
      """
  ),
]

/// The rules that fuzzing mode 2 validates against, `nil` for the root.
package let fuzzFixedRules: [String?] = [
  nil, "COSE_Sign1_Tagged", "COSE_Sign", "COSE_Encrypt0", "COSE_Mac0", "COSE_Key", "Claims_Set", "CWT_Tagged",
  "reputation-object",
]

/// The texts that fuzzing modes 3 and 4 match against a regexp or an ABNF grammar built from the input.
package let fuzzControlTargets = ["", "a", "abc", "0123456789", "2027-01-01T00:00:00Z", "a-b_c.d", "\u{E9}\u{1F600}"]

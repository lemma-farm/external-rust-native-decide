import ReleaseCover

external_rust_via_aeneas mateiCheck from_rust gram_cert_dyadic::release_decode::wasm::check

example : mateiCheck = EulerWasmRelease.check := rfl

theorem mateiReleaseCoverAccepted : mateiCheck releaseCover = true :=
  releaseCoverPassed

#print axioms mateiReleaseCoverAccepted

module
import Joined
meta import Lean.Util.CollectAxioms

example : ∃ a b : ByteArray, a.size = blockSize ∧ b.size = blockSize ∧
    scanBytes a = true ∧ scanBytes (a ++ b) = true := joined

-- Check the complete set from this pinned fixture, including the private module names.
run_cmd do
  let expected := #[``propext, ``Classical.choice, ``Quot.sound,
    Lean.mkPrivateNameCore `Leaf `leafAccepted._native.native_decide.ax_1_1,
    Lean.mkPrivateNameCore `Joined `joinAccepted._native.native_decide.ax_1_1]
  let actual ← Lean.collectAxioms ``joined
  unless actual.qsort Lean.Name.lt == expected.qsort Lean.Name.lt do
    throwError "unexpected axioms for joined: {actual}"

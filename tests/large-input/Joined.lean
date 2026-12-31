module
public import Checker
meta import Checker
import all LeftData
import all RightData
import Leaf

private theorem joinAccepted :
    rightBytes.size = blockSize ∧ scanBytes (leftBytes ++ rightBytes) = true := by
  native_decide

public theorem joined : ∃ a b : ByteArray, a.size = blockSize ∧ b.size = blockSize ∧
    scanBytes a = true ∧ scanBytes (a ++ b) = true :=
  ⟨leftBytes, rightBytes, leafAccepted.1, joinAccepted.1, leafAccepted.2, joinAccepted.2⟩

#print axioms joined

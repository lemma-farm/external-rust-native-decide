module
public import Checker
meta import Checker
import all LeftData
import all RightData
import Leaf

private theorem joinAccepted : scanBytes (leftBytes ++ rightBytes) = true := by native_decide

public theorem joined : ∃ a b, scanBytes a = true ∧ scanBytes (a ++ b) = true :=
  ⟨leftBytes, rightBytes, leafAccepted, joinAccepted⟩

#print axioms joined

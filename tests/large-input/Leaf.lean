module
public import Checker
public import LeftData
meta import Checker
import all LeftData

public theorem leafAccepted : leftBytes.size = blockSize ∧ scanBytes leftBytes = true := by
  native_decide

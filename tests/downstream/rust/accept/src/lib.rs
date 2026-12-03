#[cfg(feature = "mirror")]
mod verdict;

#[cfg(feature = "mirror")]
pub fn accepts(input: &[u8]) -> bool {
    usize::BITS == 64 && verdict::matches(input)
}

#[cfg(not(feature = "mirror"))]
pub fn accepts(_: &[u8]) -> bool {
    false
}

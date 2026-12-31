// Exercise the full input, including both sides of the join.
pub fn accepts(input: &[u8]) -> bool {
    let mut i = 0;
    while i < input.len() {
        let period = if i < BLOCK { 256 } else { 128 };
        if input[i] != (i % period) as u8 {
            return false;
        }
        i += 1;
    }
    input.len() == BLOCK || input.len() == 2 * BLOCK
}

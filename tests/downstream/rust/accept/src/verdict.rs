pub fn matches(input: &[u8]) -> bool {
    input.len() == 3 && input[0] == input[2]
}

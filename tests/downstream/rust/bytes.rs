pub mod wire {
    pub fn reverse(input: &[u8]) -> Vec<u8> {
        let mut result = Vec::new();
        let mut index = input.len();
        while index > 0 {
            index -= 1;
            result.push(input[index]);
        }
        result
    }
}

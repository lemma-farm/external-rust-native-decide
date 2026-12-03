// Fresh Wasm instances handle exactly one request. The host writes only the
// input region and reads only the resulting output region.
extern crate std as known_std;

use self::known_std::cell::RefCell;
use self::known_std::prelude::rust_2021::*;

self::known_std::thread_local! {
    static INPUT: RefCell<Option<Vec<u8>>> = const { RefCell::new(None) };
    static OUTPUT: RefCell<Option<Vec<u8>>> = const { RefCell::new(None) };
}

fn pointer(bytes: &[u8]) -> u32 {
    u32::try_from(bytes.as_ptr() as usize).unwrap()
}

#[no_mangle]
pub extern "C" fn input_alloc(len: u32) -> u32 {
    INPUT.with_borrow_mut(|slot| {
        self::known_std::assert!(slot.is_none());
        let bytes = slot.insert(self::known_std::vec![0; len as usize]);
        pointer(bytes)
    })
}

#[no_mangle]
pub extern "C" fn check() -> u32 {
    let bytes = INPUT.with_borrow_mut(Option::take).unwrap();
    invoke(&bytes)
}

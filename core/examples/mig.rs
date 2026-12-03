fn main() {
    let path = std::env::args().nth(1).unwrap();
    match sift_core::storage::open(std::path::Path::new(&path)) {
        Ok(_) => println!("ok"),
        Err(e) => println!("err: {e}"),
    }
}

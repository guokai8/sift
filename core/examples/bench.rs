use std::time::Instant;
use sift_core::storage::{open, GroupQuery, BucketQuery};

fn main() {
    let path = "/Users/bioguo/Library/Application Support/Sift/sift.db";
    let store = open(std::path::Path::new(path)).expect("open");

    let q = GroupQuery {
        limit: 100,
        offset: 0,
        sort: "size".into(),
        descending: true,
        min_copies: 2,
        ..Default::default()
    };
    for _ in 0..3 {
        let t = Instant::now();
        let page = store.query_groups(&q).expect("groups");
        println!("query_groups: {:?} total={}", t.elapsed(), page.total);
    }

    let b = BucketQuery {
        limit: 500,
        by: "folder".into(),
        sort: "freed".into(),
        min_copies: 2,
        ..Default::default()
    };
    for _ in 0..3 {
        let t = Instant::now();
        let page = store.query_buckets(&b).expect("buckets");
        println!("query_buckets: {:?} buckets={}", t.elapsed(), page.buckets.len());
    }
}

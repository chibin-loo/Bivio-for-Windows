//! Prints forward results for every line of a file, then inverse results for points read from
//! standard input ("page x y" per line). Used to compare with the reference synctex tool.
use bivio_core::synctex::{ProjectSync, SyncTex};
use std::io::BufRead;
use std::path::Path;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (file, root, rel, lines) = (&a[1], &a[2], &a[3], a[4].parse::<u32>().unwrap());
    let sync = ProjectSync::new(SyncTex::load(Path::new(file)).unwrap(), Path::new(root), "", &[rel.clone()]);
    for l in 1..=lines {
        if let Some(h) = sync.forward(rel, l) {
            let b = h.boxes.iter().fold(h.boxes[0], |m, r| {
                let x = m.x.min(r.x);
                let y = m.y.min(r.y);
                bivio_core::synctex::Rect { x, y, w: (m.x + m.w).max(r.x + r.w) - x, h: (m.y + m.h).max(r.y + r.h) - y }
            });
            println!("F {l} {} {:.2} {:.2} {:.2} {:.2}", h.page, b.x, b.y, b.w, b.h);
        }
    }
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let p: Vec<f64> = line.split_whitespace().filter_map(|s| s.parse().ok()).collect();
        if p.len() == 3 {
            let r = sync.inverse(p[0] as u32, p[1], p[2]);
            match r {
                Some((f, l)) => println!("I {line} {f} {l}"),
                None => println!("I {line} - 0"),
            }
        }
    }
}

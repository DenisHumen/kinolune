// SPDX-License-Identifier: MPL-2.0
//! `cargo run --release --example translate -- <model.bin> <vocab.spm> <title>…`

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [model, vocab, titles @ ..] = &args[..] else {
        return Err("usage: translate <model.bin> <vocab.spm> <title>…".into());
    };
    let start = std::time::Instant::now();
    let translator = pa_translate::Translator::new(std::fs::read(model)?, &std::fs::read(vocab)?)?;
    eprintln!("loaded in {:?}", start.elapsed());
    for title in titles {
        let start = std::time::Instant::now();
        let found = translator.translate(title, 4);
        println!("{title} → {} ({:?})", found.join(" | "), start.elapsed());
    }
    Ok(())
}

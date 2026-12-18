//! Binary `poste-tool` (`poste tool …`): see the library.

fn main() {
    let argv: Vec<String> = std::env::args().skip(1).collect();
    std::process::exit(poste_tool::run(&argv));
}

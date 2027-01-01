fn main() {
    // The page is the shared web window's own files; rebuild when they change.
    println!("cargo:rerun-if-changed=../../Sources/MantriAppUI/Web");
    tauri_build::build();
}

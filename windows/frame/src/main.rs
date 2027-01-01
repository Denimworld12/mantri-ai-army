// A window program on Windows: no console window of its own in a release build.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    mantri_frame::run();
}

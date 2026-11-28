fn main() {
    let libmpegh_root = std::env::var("LIBMPEGH_ROOT")
        .unwrap_or_else(|_| r"C:\OmniFusion\modules\libmpegh".to_string());
    let libmpegh_lib = std::env::var("LIBMPEGH_LIB_DIR")
        .unwrap_or_else(|_| format!(r"{libmpegh_root}\build-x64\Release"));

    println!("cargo:rerun-if-changed=csrc/mpegh_shim.c");
    println!("cargo:rustc-link-search=native={libmpegh_lib}");
    println!("cargo:rustc-link-lib=static=ia_mpeghd_lib");

    cc::Build::new()
        .file("csrc/mpegh_shim.c")
        .include(format!(r"{libmpegh_root}\decoder"))
        .include(format!(r"{libmpegh_root}\decoder\x86_64"))
        .compile("mpegh_shim");
}

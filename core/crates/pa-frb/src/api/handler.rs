// SPDX-License-Identifier: MPL-2.0
//! How the calls of Dart are run. The codegen finds the name below and uses it
//! instead of its own handler.

use crate::frb_generated::FLUTTER_RUST_BRIDGE_CODEGEN_VERSION;
use crate::threads::Threads;

flutter_rust_bridge::for_generated::lazy_static! {
    pub static ref FLUTTER_RUST_BRIDGE_HANDLER: flutter_rust_bridge::DefaultHandler<Threads> = {
        assert_eq!(
            FLUTTER_RUST_BRIDGE_CODEGEN_VERSION,
            flutter_rust_bridge::for_generated::FLUTTER_RUST_BRIDGE_RUNTIME_VERSION,
            "the codegen and the runtime of flutter_rust_bridge differ",
        );
        flutter_rust_bridge::DefaultHandler::new_simple(Threads::default())
    };
}

//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

// Implemented in Swift (LanternInject/Inject.swift).
extern void lantern_inject_start(void);

// Runs when dyld loads the library: after the app's images are mapped, before its `main`.
__attribute__((constructor)) static void lantern_inject_load(void) {
    lantern_inject_start();
}

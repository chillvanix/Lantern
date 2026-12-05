//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#pragma once

#include <mutex>
#include <vector>

#include "jni_support.h"
#include "managed_agent.h"

namespace lantern {

/// Where the agent reaches into the app, with JVMTI breakpoints rather than rewritten bytecode:
/// a breakpoint changes nothing in the app's classes, and in a debuggable app (the only kind
/// an agent can attach to) it costs no more than a debugger's.
///
/// - `Instrumentation.callApplicationOnCreate(Application)`: the moment the Application exists,
///   just before its `onCreate`; Lantern starts there, with it, as the SDK's startup
///   initializer would.
/// - `OkHttpClient(Builder)`, the constructor every client is built through, the default
///   `OkHttpClient()` and `Builder.build()` alike: Lantern adds its interceptor to the builder
///   before the client copies the interceptor list. The class is hooked when it is prepared,
///   or at once if the app already loaded it.
///
/// Arguments are read at a method's first instruction, where ART still holds them in the
/// method's last registers (`this` first) — which is what a JVMTI slot is on ART.
class Hooks {
public:
    explicit Hooks(ManagedAgent& managed) : managed_(managed) {}

    /// Requests the capabilities and events the hooks need and sets the first breakpoints.
    /// Returns false, having logged why, when this runtime can't provide them.
    bool Install(jvmtiEnv* jvmti, JNIEnv* env);

    /// For an agent attached to a running app: hands Lantern the Application that already
    /// exists. A no-op while the app is still starting, when the breakpoint will.
    void StartWithExistingApplication(JNIEnv* env);

private:
    static void JNICALL OnClassPrepare(jvmtiEnv* jvmti, JNIEnv* env, jthread thread, jclass klass);
    static void JNICALL OnBreakpoint(jvmtiEnv* jvmti, JNIEnv* env, jthread thread, jmethodID method, jlocation location);
    static Hooks* From(jvmtiEnv* jvmti);

    void HookIfOkHttpClient(JNIEnv* env, jclass klass);
    void HookLoadedOkHttpClients(JNIEnv* env);
    void Breakpoint(JNIEnv* env, jthread thread, jmethodID method);
    /// The argument at `index` (1 is the first after `this`) of the method stopped at its start.
    jobject Argument(jthread thread, jmethodID method, jint index);
    /// Clears every breakpoint and stops listening for classes: the agent keeps out of this app.
    void RemoveAll();

    ManagedAgent& managed_;
    jvmtiEnv* jvmti_ = nullptr;
    jmethodID application_on_create_ = nullptr;
    std::mutex mutex_;
    std::vector<jmethodID> client_constructors_;  // Guarded by mutex_; one per OkHttp class loader.
};

}  // namespace lantern

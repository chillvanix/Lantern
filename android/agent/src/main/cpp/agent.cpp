//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

// The entry point ART calls when a host attaches Lantern's agent to a debuggable app:
//
//   am start --attach-agent-bind '<code_cache>/lantern/liblantern_agent.so=<code_cache>/lantern/lantern-agent.apk' -n …
//   am attach-agent <package> '<code_cache>/lantern/liblantern_agent.so=<code_cache>/lantern/lantern-agent.apk'
//
// The text after `=` is the agent's option: the bundle with the SDK's code (docs/android-no-sdk.md).

#include <string>
#include <utility>

#include "hooks.h"
#include "jni_support.h"
#include "managed_agent.h"

namespace lantern {
namespace {

/// Everything the agent keeps, once per process. It lives as long as the process: ART never
/// unloads an agent, and the hooks it installed call into it until the end.
struct Agent {
    explicit Agent(std::string bundle_path) : managed(std::move(bundle_path)), hooks(managed) {}

    ManagedAgent managed;
    Hooks hooks;
};

/// The system property that marks a process the agent already runs in.
constexpr const char* kAttachedProperty = "dev.lantern.agent.attached";

/// Whether this is the first agent in the process, which then claims it.
///
/// ART may attach the agent more than once, and may load the library into a different linker
/// namespace each time — a separate copy, with statics of its own: `am start
/// --attach-agent-bind` attaches before binding the app, in the platform's namespace, and
/// again while binding it, in the app's. So the mark lives where every copy sees it, in the
/// Java runtime. Agents attach on the app's main thread, one after another, so checking and
/// setting it needs no lock.
bool ClaimProcess(JNIEnv* env) {
    LocalRef<jclass> system(env, env->FindClass("java/lang/System"));
    jmethodID get_property =
        env->GetStaticMethodID(system.get(), "getProperty", "(Ljava/lang/String;)Ljava/lang/String;");
    jmethodID set_property =
        env->GetStaticMethodID(system.get(), "setProperty", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
    LocalRef<jstring> name(env, env->NewStringUTF(kAttachedProperty));
    LocalRef<jobject> existing(env, env->CallStaticObjectMethod(system.get(), get_property, name.get()));
    if (existing) return false;

    LocalRef<jstring> value(env, env->NewStringUTF("true"));
    LocalRef<jobject> previous(env, env->CallStaticObjectMethod(system.get(), set_property, name.get(), value.get()));
    return !ClearException(env, "marking the process as inspected");
}

jint Attach(JavaVM* vm, const char* options) {
    const std::string bundle_path = options == nullptr ? "" : options;
    if (bundle_path.empty()) {
        LANTERN_LOG_ERROR("Lantern's agent needs its bundle: attach it as '<agent.so>=<lantern-agent.apk>'.");
        return JNI_ERR;
    }

    jvmtiEnv* jvmti = nullptr;
    JNIEnv* env = nullptr;
    // ART offers full JVMTI to debuggable apps only, which is the build guard's rule as well.
    if (vm->GetEnv(reinterpret_cast<void**>(&jvmti), JVMTI_VERSION_1_2) != JNI_OK ||
        vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) {
        LANTERN_LOG_ERROR("Lantern's agent got no JVMTI from this runtime: the app must be debuggable.");
        return JNI_ERR;
    }
    if (!ClaimProcess(env)) {
        jvmti->DisposeEnvironment();
        return JNI_OK;
    }

    // Never deleted: see Agent.
    auto* agent = new Agent(bundle_path);
    if (!agent->hooks.Install(jvmti, env)) return JNI_ERR;
    LANTERN_LOG_INFO("Lantern's agent is attached.");
    agent->hooks.StartWithExistingApplication(env);
    return JNI_OK;
}

}  // namespace
}  // namespace lantern

/// Called each time ART attaches the agent; only the first in a process does anything (see ClaimProcess).
extern "C" JNIEXPORT jint JNICALL Agent_OnAttach(JavaVM* vm, char* options, void* /* reserved */) {
    return lantern::Attach(vm, options);
}

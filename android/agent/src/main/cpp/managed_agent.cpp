//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#include "managed_agent.h"

#include <utility>

namespace lantern {

namespace {

constexpr const char* kAgentClassName = "dev.lantern.android.agent.LanternAgent";

/// The class loader that defined `object`'s class.
jobject ClassLoaderOf(JNIEnv* env, jobject object) {
    LocalRef<jclass> object_class(env, env->GetObjectClass(object));
    LocalRef<jclass> class_class(env, env->FindClass("java/lang/Class"));
    jmethodID get_class_loader = env->GetMethodID(class_class.get(), "getClassLoader", "()Ljava/lang/ClassLoader;");
    return env->CallObjectMethod(object_class.get(), get_class_loader);
}

/// The class loader of an Application: the app's own, also for a plain android.app.Application,
/// whose class is the platform's.
jobject ClassLoaderOfApplication(JNIEnv* env, jobject application) {
    LocalRef<jclass> context_class(env, env->FindClass("android/content/Context"));
    jmethodID get_class_loader = env->GetMethodID(context_class.get(), "getClassLoader", "()Ljava/lang/ClassLoader;");
    return env->CallObjectMethod(application, get_class_loader);
}

}  // namespace

ManagedAgent::ManagedAgent(std::string bundle_path) : bundle_path_(std::move(bundle_path)) {}

bool ManagedAgent::ApplicationCreated(JNIEnv* env, jobject application) {
    LocalRef<jobject> app_class_loader(env, ClassLoaderOfApplication(env, application));
    if (ClearException(env, "reading the app's class loader") || Load(env, app_class_loader.get()) != State::kOn) {
        return false;
    }
    env->CallStaticVoidMethod(agent_class_, application_created_, application);
    ClearException(env, "starting Lantern");
    return true;
}

bool ManagedAgent::ClientBuilding(JNIEnv* env, jobject builder) {
    // OkHttp's class loader is the app's: the bundle doesn't carry OkHttp. A client built
    // before Application.onCreate (by a content provider) thus loads the agent early.
    LocalRef<jobject> app_class_loader(env, ClassLoaderOf(env, builder));
    if (ClearException(env, "reading OkHttp's class loader") || Load(env, app_class_loader.get()) != State::kOn) {
        return false;
    }
    env->CallStaticVoidMethod(agent_class_, client_building_, builder);
    ClearException(env, "adding Lantern to an OkHttp client");
    return true;
}

ManagedAgent::State ManagedAgent::Load(JNIEnv* env, jobject app_class_loader) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (state_ == State::kNotLoaded) {
        state_ = LoadLocked(env, app_class_loader) ? State::kOn : State::kOff;
    }
    return state_;
}

bool ManagedAgent::LoadLocked(JNIEnv* env, jobject app_class_loader) {
    LocalRef<jclass> loader_class(env, env->FindClass("dalvik/system/DelegateLastClassLoader"));
    jmethodID loader_init = env->GetMethodID(loader_class.get(), "<init>", "(Ljava/lang/String;Ljava/lang/ClassLoader;)V");
    LocalRef<jstring> bundle_path(env, env->NewStringUTF(bundle_path_.c_str()));
    LocalRef<jobject> bundle_loader(env, env->NewObject(loader_class.get(), loader_init, bundle_path.get(), app_class_loader));
    if (ClearException(env, "opening the agent's bundle")) {
        LANTERN_LOG_ERROR("Lantern's agent couldn't open its bundle at %s; push it again.", bundle_path_.c_str());
        return false;
    }

    LocalRef<jclass> class_loader_class(env, env->FindClass("java/lang/ClassLoader"));
    jmethodID load_class = env->GetMethodID(class_loader_class.get(), "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
    LocalRef<jstring> agent_class_name(env, env->NewStringUTF(kAgentClassName));
    LocalRef<jclass> agent_class(
        env, static_cast<jclass>(env->CallObjectMethod(bundle_loader.get(), load_class, agent_class_name.get())));
    if (ClearException(env, "loading the agent from its bundle")) return false;

    jmethodID attach = env->GetStaticMethodID(agent_class.get(), "attach", "(Ljava/lang/ClassLoader;)Z");
    application_created_ = env->GetStaticMethodID(agent_class.get(), "applicationCreated", "(Landroid/app/Application;)V");
    client_building_ = env->GetStaticMethodID(agent_class.get(), "okHttpClientBuilding", "(Ljava/lang/Object;)V");
    if (ClearException(env, "finding the agent's entry points")) return false;

    const bool runs = env->CallStaticBooleanMethod(agent_class.get(), attach, app_class_loader);
    if (ClearException(env, "attaching the agent") || !runs) return false;

    agent_class_ = static_cast<jclass>(env->NewGlobalRef(agent_class.get()));
    return true;
}

}  // namespace lantern

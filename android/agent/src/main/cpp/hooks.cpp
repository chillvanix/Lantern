//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#include "hooks.h"

#include <algorithm>
#include <cstring>

namespace lantern {

namespace {

constexpr const char* kOkHttpClientSignature = "Lokhttp3/OkHttpClient;";
constexpr const char* kClientConstructorSignature = "(Lokhttp3/OkHttpClient$Builder;)V";

/// `klass`'s constructor with `signature`, found through JVMTI rather than JNI's GetMethodID,
/// which would initialize the class while it is still being prepared.
jmethodID FindConstructor(jvmtiEnv* jvmti, jclass klass, const char* signature) {
    jint count = 0;
    JvmtiMemory<jmethodID*> methods(jvmti);
    if (jvmti->GetClassMethods(klass, &count, methods.out()) != JVMTI_ERROR_NONE) return nullptr;
    for (jint index = 0; index < count; ++index) {
        JvmtiMemory<char*> name(jvmti);
        JvmtiMemory<char*> method_signature(jvmti);
        if (jvmti->GetMethodName(methods.get()[index], name.out(), method_signature.out(), nullptr) != JVMTI_ERROR_NONE) {
            continue;
        }
        if (std::strcmp(name.get(), "<init>") == 0 && std::strcmp(method_signature.get(), signature) == 0) {
            return methods.get()[index];
        }
    }
    return nullptr;
}

}  // namespace

bool Hooks::Install(jvmtiEnv* jvmti, JNIEnv* env) {
    jvmti_ = jvmti;

    jvmtiCapabilities capabilities = {};
    capabilities.can_generate_breakpoint_events = 1;
    capabilities.can_access_local_variables = 1;
    if (jvmti->AddCapabilities(&capabilities) != JVMTI_ERROR_NONE) {
        LANTERN_LOG_ERROR("Lantern's agent can't set breakpoints in this app; Lantern stays off.");
        return false;
    }

    jvmtiEventCallbacks callbacks = {};
    callbacks.ClassPrepare = OnClassPrepare;
    callbacks.Breakpoint = OnBreakpoint;
    jvmti->SetEnvironmentLocalStorage(this);
    jvmti->SetEventCallbacks(&callbacks, sizeof(callbacks));

    LocalRef<jclass> instrumentation(env, env->FindClass("android/app/Instrumentation"));
    application_on_create_ =
        env->GetMethodID(instrumentation.get(), "callApplicationOnCreate", "(Landroid/app/Application;)V");
    if (ClearException(env, "finding Instrumentation.callApplicationOnCreate") ||
        jvmti->SetBreakpoint(application_on_create_, 0) != JVMTI_ERROR_NONE) {
        LANTERN_LOG_ERROR("Lantern's agent can't see the app start; Lantern stays off.");
        return false;
    }

    jvmti->SetEventNotificationMode(JVMTI_ENABLE, JVMTI_EVENT_BREAKPOINT, nullptr);
    // Listening first, then looking at what is loaded: a class prepared in between is seen
    // twice, which HookIfOkHttpClient allows, rather than not at all.
    jvmti->SetEventNotificationMode(JVMTI_ENABLE, JVMTI_EVENT_CLASS_PREPARE, nullptr);
    HookLoadedOkHttpClients(env);
    return true;
}

void Hooks::StartWithExistingApplication(JNIEnv* env) {
    LocalRef<jclass> activity_thread(env, env->FindClass("android/app/ActivityThread"));
    jmethodID current_application =
        env->GetStaticMethodID(activity_thread.get(), "currentApplication", "()Landroid/app/Application;");
    if (ClearException(env, "looking for the app's Application")) return;
    LocalRef<jobject> application(env, env->CallStaticObjectMethod(activity_thread.get(), current_application));
    if (ClearException(env, "looking for the app's Application") || !application) return;

    jvmti_->ClearBreakpoint(application_on_create_, 0);
    if (!managed_.ApplicationCreated(env, application.get())) RemoveAll();
}

void JNICALL Hooks::OnClassPrepare(jvmtiEnv* jvmti, JNIEnv* env, jthread, jclass klass) {
    From(jvmti)->HookIfOkHttpClient(env, klass);
}

void JNICALL Hooks::OnBreakpoint(jvmtiEnv* jvmti, JNIEnv* env, jthread thread, jmethodID method, jlocation) {
    From(jvmti)->Breakpoint(env, thread, method);
}

Hooks* Hooks::From(jvmtiEnv* jvmti) {
    void* hooks = nullptr;
    jvmti->GetEnvironmentLocalStorage(&hooks);
    return static_cast<Hooks*>(hooks);
}

void Hooks::HookIfOkHttpClient(JNIEnv*, jclass klass) {
    JvmtiMemory<char*> signature(jvmti_);
    if (jvmti_->GetClassSignature(klass, signature.out(), nullptr) != JVMTI_ERROR_NONE) return;
    if (std::strcmp(signature.get(), kOkHttpClientSignature) != 0) return;

    jmethodID constructor = FindConstructor(jvmti_, klass, kClientConstructorSignature);
    if (constructor == nullptr) {
        LANTERN_LOG_WARN("This app's OkHttp has no OkHttpClient(Builder); Lantern doesn't record its calls.");
        return;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    if (std::find(client_constructors_.begin(), client_constructors_.end(), constructor) != client_constructors_.end()) {
        return;
    }
    if (jvmti_->SetBreakpoint(constructor, 0) == JVMTI_ERROR_NONE) client_constructors_.push_back(constructor);
}

void Hooks::HookLoadedOkHttpClients(JNIEnv* env) {
    jint count = 0;
    JvmtiMemory<jclass*> classes(jvmti_);
    if (jvmti_->GetLoadedClasses(&count, classes.out()) != JVMTI_ERROR_NONE) return;
    for (jint index = 0; index < count; ++index) {
        HookIfOkHttpClient(env, classes.get()[index]);
        env->DeleteLocalRef(classes.get()[index]);
    }
}

void Hooks::Breakpoint(JNIEnv* env, jthread thread, jmethodID method) {
    bool stays_on = true;
    if (method == application_on_create_) {
        jvmti_->ClearBreakpoint(method, 0);  // A process creates one Application.
        LocalRef<jobject> application(env, Argument(thread, method, 1));
        if (application) stays_on = managed_.ApplicationCreated(env, application.get());
    } else {
        LocalRef<jobject> builder(env, Argument(thread, method, 1));
        if (builder) stays_on = managed_.ClientBuilding(env, builder.get());
    }
    if (!stays_on) RemoveAll();
}

jobject Hooks::Argument(jthread thread, jmethodID method, jint index) {
    jint registers = 0;
    jint arguments = 0;
    jobject value = nullptr;
    if (jvmti_->GetMaxLocals(method, &registers) != JVMTI_ERROR_NONE ||
        jvmti_->GetArgumentsSize(method, &arguments) != JVMTI_ERROR_NONE ||
        jvmti_->GetLocalObject(thread, 0, registers - arguments + index, &value) != JVMTI_ERROR_NONE) {
        LANTERN_LOG_WARN("Lantern's agent couldn't read a hooked method's argument.");
        return nullptr;
    }
    return value;
}

void Hooks::RemoveAll() {
    jvmti_->SetEventNotificationMode(JVMTI_DISABLE, JVMTI_EVENT_CLASS_PREPARE, nullptr);
    jvmti_->ClearBreakpoint(application_on_create_, 0);
    std::lock_guard<std::mutex> lock(mutex_);
    for (jmethodID constructor : client_constructors_) jvmti_->ClearBreakpoint(constructor, 0);
    client_constructors_.clear();
}

}  // namespace lantern

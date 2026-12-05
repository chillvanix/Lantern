//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#pragma once

#include <android/log.h>
#include <jni.h>
#include <jvmti.h>

namespace lantern {

/// The SDK's own Logcat tag: the logs inspector skips it, so the agent's diagnostics never show
/// up as the app's lines.
inline constexpr const char* kLogTag = "Lantern";

#define LANTERN_LOG_INFO(...) __android_log_print(ANDROID_LOG_INFO, ::lantern::kLogTag, __VA_ARGS__)
#define LANTERN_LOG_WARN(...) __android_log_print(ANDROID_LOG_WARN, ::lantern::kLogTag, __VA_ARGS__)
#define LANTERN_LOG_ERROR(...) __android_log_print(ANDROID_LOG_ERROR, ::lantern::kLogTag, __VA_ARGS__)

/// A JNI local reference, deleted when it goes out of scope. The hooks run inside the app's own
/// frames, whose local reference table isn't the agent's to fill.
template <typename T>
class LocalRef {
public:
    LocalRef(JNIEnv* env, T ref) : env_(env), ref_(ref) {}
    ~LocalRef() {
        if (ref_ != nullptr) env_->DeleteLocalRef(ref_);
    }
    LocalRef(const LocalRef&) = delete;
    LocalRef& operator=(const LocalRef&) = delete;

    T get() const { return ref_; }
    explicit operator bool() const { return ref_ != nullptr; }

private:
    JNIEnv* env_;
    T ref_;
};

/// Memory JVMTI allocated for a result, handed back with Deallocate when it goes out of scope.
template <typename T>
class JvmtiMemory {
public:
    explicit JvmtiMemory(jvmtiEnv* jvmti) : jvmti_(jvmti) {}
    ~JvmtiMemory() {
        if (pointer_ != nullptr) jvmti_->Deallocate(reinterpret_cast<unsigned char*>(pointer_));
    }
    JvmtiMemory(const JvmtiMemory&) = delete;
    JvmtiMemory& operator=(const JvmtiMemory&) = delete;

    /// Where JVMTI writes the pointer it allocated.
    T* out() { return &pointer_; }
    T get() const { return pointer_; }

private:
    jvmtiEnv* jvmti_;
    T pointer_ = nullptr;
};

/// Logs a pending Java exception with its stack trace and clears it, so that nothing the agent
/// does can throw into the app's code. Returns whether there was one.
bool ClearException(JNIEnv* env, const char* during);

}  // namespace lantern

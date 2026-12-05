//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#include "jni_support.h"

namespace lantern {

bool ClearException(JNIEnv* env, const char* during) {
    if (!env->ExceptionCheck()) return false;
    LocalRef<jthrowable> exception(env, env->ExceptionOccurred());
    env->ExceptionClear();

    // Log.getStackTraceString, rather than ExceptionDescribe, whose stderr goes nowhere on Android.
    LocalRef<jclass> log_class(env, env->FindClass("android/util/Log"));
    jmethodID stack_trace_string =
        env->GetStaticMethodID(log_class.get(), "getStackTraceString", "(Ljava/lang/Throwable;)Ljava/lang/String;");
    LocalRef<jstring> trace(
        env, static_cast<jstring>(env->CallStaticObjectMethod(log_class.get(), stack_trace_string, exception.get())));
    if (env->ExceptionCheck() || !trace) {
        env->ExceptionClear();
        LANTERN_LOG_ERROR("Lantern's agent failed while %s.", during);
        return true;
    }
    const char* text = env->GetStringUTFChars(trace.get(), nullptr);
    LANTERN_LOG_ERROR("Lantern's agent failed while %s: %s", during, text);
    env->ReleaseStringUTFChars(trace.get(), text);
    return true;
}

}  // namespace lantern

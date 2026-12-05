//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#pragma once

#include <mutex>
#include <string>

#include "jni_support.h"

namespace lantern {

/// The agent's Kotlin half (dev.lantern.android.agent.LanternAgent), and the one place that
/// calls it. It is loaded from the bundle the first time a hook needs it, because only then
/// is the app's class loader at hand: when ART attaches the agent, the app's code isn't
/// loaded yet.
///
/// The bundle gets a `DelegateLastClassLoader` of its own, child of the app's: the platform's
/// classes come first, then the bundle's, then the app's. So an app with its own Kotlin,
/// coroutines or serialization (most have them) keeps its versions while Lantern runs on the
/// ones it was built with — the isolation Inject/ gets on iOS by renaming the SDK's modules —
/// and what the bundle doesn't carry, OkHttp, is the app's.
///
/// Every call is safe from any thread; the hooks it is called from run on the app's threads.
class ManagedAgent {
public:
    explicit ManagedAgent(std::string bundle_path);

    /// Hands the app's Application to Lantern, which starts unless the app refuses it. Returns
    /// whether the agent stays on: false once it decided to keep out of this app.
    bool ApplicationCreated(JNIEnv* env, jobject application);

    /// Gives Lantern the chance to add its interceptor to an OkHttpClient.Builder the app is
    /// about to build a client from. Returns whether the agent stays on.
    bool ClientBuilding(JNIEnv* env, jobject builder);

private:
    enum class State { kNotLoaded, kOn, kOff };

    /// Loads the Kotlin half with `app_class_loader` as its parent, once, and asks it whether
    /// to run in this app. Returns the state it settled on.
    State Load(JNIEnv* env, jobject app_class_loader);
    bool LoadLocked(JNIEnv* env, jobject app_class_loader);

    const std::string bundle_path_;
    std::mutex mutex_;
    State state_ = State::kNotLoaded;
    jclass agent_class_ = nullptr;  // A global reference once loaded.
    jmethodID application_created_ = nullptr;
    jmethodID client_building_ = nullptr;
};

}  // namespace lantern

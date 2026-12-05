#
#  Lantern — https://github.com/chillvanix/Lantern
#  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
#

# liblantern_agent.so: the native half of Lantern's agent (see ../../../build.gradle.kts).
cmake_minimum_required(VERSION 3.22)
project(lantern_agent CXX)

# JVMTI's header is part of every JDK and of no NDK. It is copied on its own into the build
# folder, so that its `#include "jni.h"` finds the NDK's jni.h rather than the JDK's desktop one.
if(NOT LANTERN_JDK_INCLUDE_DIR OR NOT EXISTS "${LANTERN_JDK_INCLUDE_DIR}/jvmti.h")
    message(FATAL_ERROR "jvmti.h not found in LANTERN_JDK_INCLUDE_DIR (${LANTERN_JDK_INCLUDE_DIR}); run the build with a JDK.")
endif()
configure_file("${LANTERN_JDK_INCLUDE_DIR}/jvmti.h" "${CMAKE_CURRENT_BINARY_DIR}/jvmti/jvmti.h" COPYONLY)

add_library(lantern_agent SHARED
    agent.cpp
    hooks.cpp
    jni_support.cpp
    managed_agent.cpp
)

target_include_directories(lantern_agent PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/jvmti")
target_compile_options(lantern_agent PRIVATE -Wall -Wextra -Werror -fvisibility=hidden)
target_link_libraries(lantern_agent PRIVATE log)
# Agent_OnAttach is the library's only export; 16 KiB pages, which Android 15 devices may use.
target_link_options(lantern_agent PRIVATE -Wl,--exclude-libs,ALL -Wl,-z,max-page-size=16384)

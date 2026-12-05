# Builds CEF's C++ wrapper (libcef_dll_wrapper) from the CEF distribution in CEF_ROOT; the app and
# the Chromium helpers link it (tools/setup.sh).
cmake_minimum_required(VERSION 3.21)
project(CEFWrapper LANGUAGES C CXX OBJCXX)
list(APPEND CMAKE_MODULE_PATH "${CEF_ROOT}/cmake")
find_package(CEF REQUIRED)
# Source paths compiled into the wrapper (its checks name their file) start at «cef/», not at the folder of the
# person or machine that built it.
add_compile_options("-ffile-prefix-map=${CEF_ROOT}/=cef/")
add_subdirectory("${CEF_LIBCEF_DLL_WRAPPER_PATH}" libcef_dll_wrapper)

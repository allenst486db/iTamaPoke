cmake_minimum_required(VERSION 3.22.1)
project(tamapoke C CXX)

# browser_ver/native/wear/app/src/main/cpp -> repository root
get_filename_component(REPO ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../.. ABSOLUTE)

# --- QuickJS-ng: fetched at configure time, not vendored -------------------
include(FetchContent)
FetchContent_Declare(quickjs
  URL https://github.com/quickjs-ng/quickjs/archive/refs/tags/v0.18.0.tar.gz
  URL_HASH SHA256=28bcd89aa3683fd2a946537e5ce3f11cc46b5cbf3383c7561aaef3df5ff9f1dd
  DOWNLOAD_EXTRACT_TIMESTAMP TRUE
)
FetchContent_GetProperties(quickjs)
if(NOT quickjs_POPULATED)
  FetchContent_Populate(quickjs)  # sources only; its own CMakeLists builds tools we don't want
endif()
set(QJS ${quickjs_SOURCE_DIR})

add_library(qjs STATIC ${QJS}/dtoa.c ${QJS}/libregexp.c ${QJS}/libunicode.c ${QJS}/quickjs.c)
target_compile_definitions(qjs PRIVATE _GNU_SOURCE)
target_compile_options(qjs PRIVATE -O2 -w -funsigned-char)
target_include_directories(qjs PUBLIC ${QJS})

# --- JS <-> C bindings for every EMSCRIPTEN_KEEPALIVE export in browser_ver/core
find_package(Python3 REQUIRED COMPONENTS Interpreter)
set(GLUE ${REPO}/browser_ver/core/browser_glue.cpp ${REPO}/browser_ver/core/browser_battle.cpp ${REPO}/browser_ver/core/browser_card2.cpp)
set(GEN ${CMAKE_CURRENT_BINARY_DIR}/core_bindings.gen.cpp)
add_custom_command(
  OUTPUT ${GEN}
  COMMAND ${Python3_EXECUTABLE} ${REPO}/browser_ver/native/wear/tools/gen_bindings.py ${GEN}
  DEPENDS ${GLUE} ${REPO}/browser_ver/native/wear/tools/gen_bindings.py
  COMMENT "Generating QuickJS bindings for the game core"
)

# --- the game core: the same files browser_ver/build.sh compiles to WASM ----
add_library(tamapoke SHARED
  host.cpp
  ${GEN}
  ${GLUE}
  ${REPO}/Sources/Core/hangul.cpp
  ${REPO}/upstream-expanded/pet.cpp
  ${REPO}/upstream-expanded/i18n.cpp
  ${REPO}/upstream-expanded/battle.cpp
)
set_target_properties(tamapoke PROPERTIES CXX_STANDARD 17 CXX_STANDARD_REQUIRED ON)
# Same include order as build.sh: the browser shims (Arduino.h/Preferences.h)
# win over Sources/Core's iOS ones.
target_include_directories(tamapoke PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/shim
  ${REPO}/upstream-expanded
  ${REPO}/browser_ver/core
  ${REPO}/browser_ver/core/shim
  ${REPO}/Sources/Core
)
target_compile_options(tamapoke PRIVATE -O2 -Wno-format-security)
target_link_libraries(tamapoke qjs android log m)
target_link_options(tamapoke PRIVATE "-Wl,-z,max-page-size=16384")

#!/bin/bash
set -ex

RIME_ROOT="$(cd "$(dirname "$0")"; pwd)"

echo ${RIME_ROOT}

cd ${RIME_ROOT}/librime
git submodule update --init


if [[ ! -f ${RIME_ROOT}/librime.patch.apply ]]
then
    touch ${RIME_ROOT}/librime.patch.apply
    git apply ${RIME_ROOT}/librime.patch >/dev/null 2>&1
fi

# install lua plugin
# TODO: 这里是临时解决方案. 非librime官方方法.
# 可能是个人能力问题, 使用官方的方法始终无法加载lua模块. 临时使用此方法. 希望以后可以解决这个问题.
# 注意: 改写代码后发现 gear 模块也无法加载. 所以代码中同时将gear模块添加进去.
rm -rf ${RIME_ROOT}/librime/plugins/lua
${RIME_ROOT}/librime/install-plugins.sh imfuxiao/librime-lua@master
rm -rf ${RIME_ROOT}/librime/src/rime/lua && \
  mkdir ${RIME_ROOT}/librime/src/rime/lua && \
  cp -R ${RIME_ROOT}/librime/plugins/lua/src/* ${RIME_ROOT}/librime/src/rime/lua && \
  rm -rf ${RIME_ROOT}/librime/plugins/lua

# librime-lua@master now uses std::filesystem::exists and an unqualified
# `path` in types.cc, but includes neither <filesystem> nor the `path` alias
# newer librime provides (it relied on a transitive include that no longer
# exists). librime 1.8.5 provides neither, so patch the installed copy.
# The fallback COMPAT specialization (instantiated with Deployer, whose dirs
# are plain strings in 1.8.5) needs the include; the SFINAE-disabled
# specialization still needs `path` to parse, hence the using-declaration.
types_cc=${RIME_ROOT}/librime/src/rime/lua/types.cc
grep -q '#include <filesystem>' "$types_cc" || \
  perl -pi -e 's/#include <chrono>/#include <chrono>\n#include <filesystem>/' "$types_cc"
grep -q 'using std::filesystem::path;' "$types_cc" || \
  perl -pi -e 's/^using namespace rime;$/using namespace rime;\nusing std::filesystem::path;/' "$types_cc"

# C++17 side effect (run #39): the plugin's optional.h switches to
# `using std::optional;` at C++17, while `using namespace rime;` still
# brings in rime::optional (boost::optional). A bare `optional<...>` is
# then ambiguous (types_ext.cc:272: `reference to 'optional' is ambiguous`).
# The plugin's own C++17 design means std::optional (optional.h includes
# luatype_std_optional.h at C++17), so qualify every bare use in the
# plugin's top-level sources. The regex only matches unqualified
# `optional<` (never std::/boost::/rime::optional, never the
# using-declarations in optional.h which have no `<`), so it is
# idempotent and a no-op where the name already resolved to std.
perl -pi -e 's/(?<![\w:])optional</std::optional</g' \
  ${RIME_ROOT}/librime/src/rime/lua/*.cc ${RIME_ROOT}/librime/src/rime/lua/*.h

# fetch vendored lua 5.4 interpreter. The plugin's own CMakeLists would use
# thirdparty/lua5.4, but this inline build globs src/rime/lua/lib/lua/ for
# the interpreter sources (see src/CMakeLists.txt below). Without it,
# librime.a ends up with undefined lua symbols and <lua.h> is missing.
# (In 2023 this worked because the Intel runner had a system lua.h in
# /usr/local/include; Apple Silicon runners do not.)
rm -rf ${RIME_ROOT}/librime/plugins/lua-thirdparty
git clone --depth 1 -b thirdparty https://github.com/hchunhui/librime-lua.git ${RIME_ROOT}/librime/plugins/lua-thirdparty
rm -rf ${RIME_ROOT}/librime/src/rime/lua/lib/lua
cp -R ${RIME_ROOT}/librime/plugins/lua-thirdparty/lua5.4 ${RIME_ROOT}/librime/src/rime/lua/lib/lua
rm -rf ${RIME_ROOT}/librime/plugins/lua-thirdparty

# install octagram plugin (local language model; same inline pattern as lua:
# iOS static linking drops unreferenced module initializers, so the plugin
# sources are copied into librime/src/rime/ and the "grammar" component is
# registered in core_module.cc below instead of the dynamic plugin mechanism.
# Only the 6 implementation files are copied; grammar_module.cc is left out
# on purpose (its RIME_REGISTER_MODULE would register "grammar" a second time).
rm -rf ${RIME_ROOT}/librime/plugins/octagram
${RIME_ROOT}/librime/install-plugins.sh lotem/librime-octagram@57d18b9f58
rm -rf ${RIME_ROOT}/librime/src/rime/octagram && \
  mkdir ${RIME_ROOT}/librime/src/rime/octagram && \
  cp ${RIME_ROOT}/librime/plugins/octagram/src/gram_db.h ${RIME_ROOT}/librime/plugins/octagram/src/gram_db.cc ${RIME_ROOT}/librime/plugins/octagram/src/gram_encoding.h ${RIME_ROOT}/librime/plugins/octagram/src/gram_encoding.cc ${RIME_ROOT}/librime/plugins/octagram/src/octagram.h ${RIME_ROOT}/librime/plugins/octagram/src/octagram.cc ${RIME_ROOT}/librime/src/rime/octagram/ && \
  rm -rf ${RIME_ROOT}/librime/plugins/octagram

# librime-octagram master targets newer librime (rime::path / MappedFile::file_path);
# 1.8.5 has neither (MappedFile takes string, accessor is file_name()).
# Minimal compat shim, upstream files only, no behavior change.
patch -d ${RIME_ROOT}/librime/src/rime/octagram -p1 < ${RIME_ROOT}/gram_db-1.8.5-compat.patch

# Step 1 (root-cause): output-only hit compression in octagram
# (Grammar::QueryCompressed; beam Query stays raw). Disabled by
# default (grammar/collocation_scale_cap unset = 0): measured to
# break the 脑子里全是你 anchor at every useful strength with the
# current gram, so it ships inert until the gram rebuild.
patch -d ${RIME_ROOT}/librime/src/rime/octagram -p1 < ${RIME_ROOT}/octagram-output-compression.patch

# Step 3 (root-cause): char-bigram backoff, BOS sentence-initial prior,
# word-cohesion backoff on bare "!" keys, lines_per_last_word knob.
# All config-gated (grammar/char_backoff_alpha, grammar/bos_alpha,
# grammar/cohesion_alpha, grammar/lines_per_last_word), inert by
# default; Hamster enables BOS 0.9 + cohesion 1.5 with the Step-3 gram.
patch -d ${RIME_ROOT}/librime/src/rime/octagram -p1 < ${RIME_ROOT}/octagram-step3.patch

# Step 4/4b/4c (build-73): BOS word-length cap (grammar/bos_max_word_length),
# beam diversity + emission prefix/head caps (grammar/diverse_head_slot,
# grammar/prefix_cap, grammar/head_cap). All config-gated, inert by
# default; Hamster enables bos_max 8 + prefix_cap 3 + head_cap 5 +
# bos_alpha 0.8 with the h7 gram. (full_word_weak_exempt experiment
# dropped at ship time per step4 report.)
patch -d ${RIME_ROOT}/librime/src/rime/octagram -p1 < ${RIME_ROOT}/octagram-step4.patch
  
# TODO: begin 改写文件内容
cat << "MODULE" | tee ${RIME_ROOT}/librime/src/rime/core_module.cc

//
// Copyright RIME Developers
// Distributed under the BSD License
//
// 2013-10-17 GONG Chen <chen.sst@gmail.com>
//

#include <rime_api.h>
#include <rime/common.h>
#include <rime/registry.h>

// built-in components
#include <rime/config.h>
#include <rime/config/plugins.h>
#include <rime/schema.h>

#include <cstdio>
#include "lua/lib/lua_templates.h"
#include "lua/lua_gears.h"
#include "octagram/octagram.h"

#include <rime/gear/abc_segmentor.h>
#include <rime/gear/affix_segmentor.h>
#include <rime/gear/ascii_composer.h>
#include <rime/gear/ascii_segmentor.h>
#include <rime/gear/charset_filter.h>
#include <rime/gear/chord_composer.h>
#include <rime/gear/echo_translator.h>
#include <rime/gear/editor.h>
#include <rime/gear/fallback_segmentor.h>
#include <rime/gear/history_translator.h>
#include <rime/gear/key_binder.h>
#include <rime/gear/matcher.h>
#include <rime/gear/navigator.h>
#include <rime/gear/punctuator.h>
#include <rime/gear/recognizer.h>
#include <rime/gear/reverse_lookup_filter.h>
#include <rime/gear/reverse_lookup_translator.h>
#include <rime/gear/schema_list_translator.h>
#include <rime/gear/script_translator.h>
#include <rime/gear/selector.h>
#include <rime/gear/shape.h>
#include <rime/gear/simplifier.h>
#include <rime/gear/single_char_filter.h>
#include <rime/gear/speller.h>
#include <rime/gear/switch_translator.h>
#include <rime/gear/table_translator.h>
#include <rime/gear/uniquifier.h>

void types_init(lua_State *L);

static bool file_exists(const char *fname) noexcept {
  FILE * const fp = fopen(fname, "r");
  if (fp) {
    fclose(fp);
    return true;
  }
  return false;
}


static void lua_init(lua_State *L) {
  const auto user_dir = std::string(RimeGetUserDataDir());
  const auto shared_dir = std::string(RimeGetSharedDataDir());

  types_init(L);
  lua_getglobal(L, "package");
  lua_pushfstring(L, "%s%slua%s?.lua;"
                     "%s%slua%s?%sinit.lua;"
                     "%s%slua%s?.lua;"
                     "%s%slua%s?%sinit.lua;",
                  user_dir.c_str(), LUA_DIRSEP, LUA_DIRSEP,
                  user_dir.c_str(), LUA_DIRSEP, LUA_DIRSEP, LUA_DIRSEP,
                  shared_dir.c_str(), LUA_DIRSEP, LUA_DIRSEP,
                  shared_dir.c_str(), LUA_DIRSEP, LUA_DIRSEP, LUA_DIRSEP);
  lua_getfield(L, -2, "path");
  lua_concat(L, 2);
  lua_setfield(L, -2, "path");
  lua_pop(L, 1);

  const auto user_file = user_dir + LUA_DIRSEP "rime.lua";
  const auto shared_file = shared_dir + LUA_DIRSEP "rime.lua";

  // use the user_file first
  // use the shared_file if the user_file doesn't exist
  if (file_exists(user_file.c_str())) {
    if (luaL_dofile(L, user_file.c_str())) {
      const char *e = lua_tostring(L, -1);
      LOG(ERROR) << "rime.lua error: " << e;
      lua_pop(L, 1);
    }
  } else if (file_exists(shared_file.c_str())) {
    if (luaL_dofile(L, shared_file.c_str())) {
      const char *e = lua_tostring(L, -1);
      LOG(ERROR) << "rime.lua error: " << e;
      lua_pop(L, 1);
    }
  } else {
    LOG(INFO) << "rime.lua info: rime.lua should be either in the "
                 "rime user data directory or in the rime shared "
                 "data directory";
  }
}

using namespace rime;
static void rime_core_initialize() {
  LOG(INFO) << "registering core components.";
  Registry& r = Registry::instance();

  auto config_builder = new ConfigComponent<ConfigBuilder>(
      [&](ConfigBuilder* builder) {
        builder->InstallPlugin(new AutoPatchConfigPlugin);
        builder->InstallPlugin(new DefaultConfigPlugin);
        builder->InstallPlugin(new LegacyPresetConfigPlugin);
        builder->InstallPlugin(new LegacyDictionaryConfigPlugin);
        builder->InstallPlugin(new BuildInfoPlugin);
        builder->InstallPlugin(new SaveOutputPlugin);
      });
  r.Register("config_builder", config_builder);

  auto config_loader =
      new ConfigComponent<ConfigLoader, DeployedConfigResourceProvider>;
  r.Register("config", config_loader);
  r.Register("schema", new SchemaComponent(config_loader));

  auto user_config =
      new ConfigComponent<ConfigLoader, UserConfigResourceProvider>(
          [](ConfigLoader* loader) {
            loader->set_auto_save(true);
          });
  r.Register("user_config", user_config);

  LOG(INFO) << "registering components from module 'gears'.";

  // processors
  r.Register("ascii_composer", new Component<AsciiComposer>);
  r.Register("chord_composer", new Component<ChordComposer>);
  r.Register("express_editor", new Component<ExpressEditor>);
  r.Register("fluid_editor", new Component<FluidEditor>);
  r.Register("fluency_editor", new Component<FluidEditor>);  // alias
  r.Register("key_binder", new Component<KeyBinder>);
  r.Register("navigator", new Component<Navigator>);
  r.Register("punctuator", new Component<Punctuator>);
  r.Register("recognizer", new Component<Recognizer>);
  r.Register("selector", new Component<Selector>);
  r.Register("speller", new Component<Speller>);
  r.Register("shape_processor", new Component<ShapeProcessor>);

  // segmentors
  r.Register("abc_segmentor", new Component<AbcSegmentor>);
  r.Register("affix_segmentor", new Component<AffixSegmentor>);
  r.Register("ascii_segmentor", new Component<AsciiSegmentor>);
  r.Register("matcher", new Component<Matcher>);
  r.Register("punct_segmentor", new Component<PunctSegmentor>);
  r.Register("fallback_segmentor", new Component<FallbackSegmentor>);

  // translators
  r.Register("echo_translator", new Component<EchoTranslator>);
  r.Register("punct_translator", new Component<PunctTranslator>);
  r.Register("table_translator", new Component<TableTranslator>);
  r.Register("script_translator", new Component<ScriptTranslator>);
  r.Register("r10n_translator", new Component<ScriptTranslator>);  // alias
  r.Register("reverse_lookup_translator",
             new Component<ReverseLookupTranslator>);
  r.Register("schema_list_translator", new Component<SchemaListTranslator>);
  r.Register("switch_translator", new Component<SwitchTranslator>);
  r.Register("history_translator", new Component<HistoryTranslator>);

  // filters
  r.Register("simplifier", new Component<Simplifier>);
  r.Register("uniquifier", new Component<Uniquifier>);
  if (!r.Find("charset_filter")) {  // allow improved implementation
    r.Register("charset_filter", new Component<CharsetFilter>);
  }
  r.Register("cjk_minifier", new Component<CharsetFilter>);  // alias
  r.Register("reverse_lookup_filter", new Component<ReverseLookupFilter>);
  r.Register("single_char_filter", new Component<SingleCharFilter>);

  // formatters
  r.Register("shape_formatter", new Component<ShapeFormatter>);

  LOG(INFO) << "registering components from module 'lua'.";

  an<Lua> lua(new Lua);
  lua->to_state(lua_init);

  r.Register("lua_translator", new LuaComponent<LuaTranslator>(lua));
  r.Register("lua_filter", new LuaComponent<LuaFilter>(lua));
  r.Register("lua_segmentor", new LuaComponent<LuaSegmentor>(lua));
  r.Register("lua_processor", new LuaComponent<LuaProcessor>(lua));

  // grammar component from the octagram plugin (see include above).
  // Registered here (not via the plugin's own grammar_module.cc) for the
  // same reason as lua/gears above: static iOS linking drops unreferenced
  // module initializers, so only core_module.cc registrations survive.
  LOG(INFO) << "registering components from module 'grammar'.";
  r.Register("grammar", new OctagramComponent);
}

static void rime_core_finalize() {
  // registered components have been automatically destroyed prior to this call
}

RIME_REGISTER_MODULE(core)


MODULE


cat << "MODULE" | tee ${RIME_ROOT}/librime/src/CMakeLists.txt
set(LIBRARY_OUTPUT_PATH ${PROJECT_BINARY_DIR}/lib)

# lua plugin: the vendored lua 5.4 interpreter lives at rime/lua/lib/lua/;
# its lua.h is included with angle brackets, so the directory must be on
# the include path (do not rely on a system lua: Apple Silicon runners
# have none in the default search path).
include_directories(rime/lua/lib/lua)

aux_source_directory(. rime_api_src)
aux_source_directory(rime rime_base_src)
aux_source_directory(rime/algo rime_algo_src)
aux_source_directory(rime/config rime_config_src)
aux_source_directory(rime/dict rime_dict_src)
aux_source_directory(rime/gear rime_gears_src)
aux_source_directory(rime/lever rime_levers_src)
aux_source_directory(rime/lua rime_lua_src)
aux_source_directory(rime/lua/lib rime_lua_lib_src)
aux_source_directory(rime/lua/lib/lua rime_lua_lib_lua_src)
# iOS has no system(): the vendored lua 5.4 loslib.c calls it via l_system,
# and the iOS SDK marks system() unavailable (run #41). Lua's own loslib.c
# already handles LUA_USE_IOS (os.execute becomes a stub returning -1).
# Scope it to loslib.c only: the other vendored lua files compiled fine
# in #41 without it, exactly as in the v0.1.0 build (whose librime.a
# contains loslib.o), so nothing else changes.
set_source_files_properties(rime/lua/lib/lua/loslib.c PROPERTIES COMPILE_DEFINITIONS LUA_USE_IOS)
aux_source_directory(rime/octagram rime_octagram_src)
if(rime_plugins_library)
  aux_source_directory(../plugins rime_plugins_src)
endif()

set(rime_core_module_src
  ${rime_api_src}
  ${rime_base_src}
  ${rime_config_src}
  ${rime_lua_src}
  ${rime_lua_lib_src}
  ${rime_lua_lib_lua_src}
  ${rime_octagram_src}
)
set(rime_dict_module_src
  ${rime_algo_src}
  ${rime_dict_src})

if(BUILD_SHARED_LIBS AND BUILD_SEPARATE_LIBS)
  set(rime_src ${rime_core_module_src})
else()
  set(rime_src
      ${rime_core_module_src}
      ${rime_dict_module_src}
      ${rime_gears_src}
      ${rime_levers_src}
      ${rime_plugins_src}
      ${rime_plugins_objs})
endif()

set(rime_optional_deps "")
if(Gflags_FOUND)
  set(rime_optional_deps ${rime_optional_deps} ${Gflags_LIBRARY})
endif()
if(ENABLE_EXTERNAL_PLUGINS)
  set(rime_optional_deps ${rime_optional_deps} dl)
endif()

set(rime_core_deps
    ${Boost_LIBRARIES}
    ${Glog_LIBRARY}
    ${YamlCpp_LIBRARY}
    ${CMAKE_THREAD_LIBS_INIT}
    ${rime_optional_deps})
set(rime_dict_deps
    ${LevelDb_LIBRARY}
    ${Marisa_LIBRARY})
set(rime_gears_deps
    ${ICONV_LIBRARIES}
    ${ICU_LIBRARIES}
    ${Opencc_LIBRARY})
set(rime_levers_deps "")

if(MINGW)
  set(rime_core_deps ${rime_core_deps} wsock32 ws2_32)
endif()

if(BUILD_SEPARATE_LIBS)
  set(rime_deps ${rime_core_deps})
else()
  set(rime_deps
    ${rime_core_deps}
    ${rime_dict_deps}
    ${rime_gears_deps}
    ${rime_levers_deps}
    ${rime_plugins_deps})
endif()


if(BUILD_SHARED_LIBS)
  add_library(rime ${rime_src})
  target_link_libraries(rime ${rime_deps})
  set_target_properties(rime PROPERTIES
    DEFINE_SYMBOL "RIME_EXPORTS"
    VERSION ${rime_version}
    SOVERSION ${rime_soversion})

  if(XCODE_VERSION)
    set_target_properties(rime PROPERTIES INSTALL_NAME_DIR "@rpath")
  endif()

  if(${CMAKE_SYSTEM_NAME} MATCHES "iOS")
    set(RIME_BUNDLE_IDENTIFIER "")
    set(RIME_BUNDLE_IDENTIFIER ${RIME_BUNDLE_IDENTIFIER})

    if (DEFINED RIME_BUNDLE_IDENTIFIER)
      message (STATUS "Using RIME_BUNDLE_IDENTIFIER: ${RIME_BUNDLE_IDENTIFIER}")
      set_xcode_property (rime PRODUCT_BUNDLE_IDENTIFIER ${RIME_BUNDLE_IDENTIFIER} All)
    else()
      message (STATUS "No RIME_BUNDLE_IDENTIFIER - with -DRIME_BUNDLE_IDENTIFIER=<rime bundle identifier>")
    endif()

    if (NOT DEFINED DEVELOPMENT_TEAM)
      message (STATUS "No DEVELOPMENT_TEAM specified - if code signing for running on an iOS devicde is required, pass a valid development team id with -DDEVELOPMENT_TEAM=<YOUR_APPLE_DEVELOPER_TEAM_ID>")
      set(CODESIGN_EMBEDDED_FRAMEWORKS 0)
    else()
      message (STATUS "Using DEVELOPMENT_TEAM: ${DEVELOPMENT_TEAM}")
      set(CODESIGN_EMBEDDED_FRAMEWORKS 1)
      set_xcode_property (rime DEVELOPMENT_TEAM ${DEVELOPMENT_TEAM} All)
    endif()
  endif()


  install(TARGETS rime DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})

  if(BUILD_SEPARATE_LIBS)
    add_library(rime-dict ${rime_dict_module_src})
    target_link_libraries(rime-dict
      ${rime_dict_deps}
      ${rime_library})
    set_target_properties(rime-dict PROPERTIES
      VERSION ${rime_version}
      SOVERSION ${rime_soversion})
    if(XCODE_VERSION)
      set_target_properties(rime-dict PROPERTIES INSTALL_NAME_DIR "@rpath")
    endif()
    install(TARGETS rime-dict DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})

    add_library(rime-gears ${rime_gears_src})
    target_link_libraries(rime-gears
      ${rime_gears_deps}
      ${rime_library}
      ${rime_dict_library})
    set_target_properties(rime-gears PROPERTIES
      VERSION ${rime_version}
      SOVERSION ${rime_soversion})
    if(XCODE_VERSION)
      set_target_properties(rime-gears PROPERTIES INSTALL_NAME_DIR "@rpath")
    endif()
    install(TARGETS rime-gears DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})

    add_library(rime-levers ${rime_levers_src})
    target_link_libraries(rime-levers
      ${rime_levers_deps}
      ${rime_library}
      ${rime_dict_library})
    set_target_properties(rime-levers PROPERTIES
      VERSION ${rime_version}
      SOVERSION ${rime_soversion})
    if(XCODE_VERSION)
      set_target_properties(rime-levers PROPERTIES INSTALL_NAME_DIR "@rpath")
    endif()
    install(TARGETS rime-levers DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})

    if(rime_plugins_library)
      add_library(rime-plugins
        ${rime_plugins_src}
        ${rime_plugins_objs})
      target_link_libraries(rime-plugins
        ${rime_plugins_deps}
        ${rime_library}
        ${rime_dict_library}
        ${rime_gears_library})
      set_target_properties(rime-plugins PROPERTIES
        VERSION ${rime_version}
        SOVERSION ${rime_soversion})
      if(XCODE_VERSION)
        set_target_properties(rime-plugins PROPERTIES INSTALL_NAME_DIR "@rpath")
      endif()
      install(TARGETS rime-plugins DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})
    endif()
  endif()
else()
  add_library(rime-static STATIC ${rime_src})
  target_link_libraries(rime-static ${rime_deps})
  set_target_properties(rime-static PROPERTIES OUTPUT_NAME "rime" PREFIX "lib")
  install(TARGETS rime-static DESTINATION ${CMAKE_INSTALL_FULL_LIBDIR})
endif()

MODULE

# TODO: end 改写文件内容



# librime dependences build
# (fork note): boost-iosx no longer produces a `dest/` install prefix (it emits
# xcframeworks). Build BOOST_ROOT layouts (include/ + lib/) from the
# xcframeworks + headers so librime's CMake find_package(Boost) can locate it.
# NOTE: do NOT lipo the device and simulator slices together. On Apple
# Silicon both slices are arm64, and lipo refuses two slices with the same
# architecture ("have the same architectures (arm64) and can't be in the
# same fat output file"). Instead build TWO prefixes, one per platform,
# each holding the single-arch .a for its platform (copied, not lipo'd),
# and point BOOST_ROOT at the right one before each librime build below.
if [[ ! -d ${RIME_ROOT}/.boost ]]
then
  mkdir -p ${RIME_ROOT}/.boost/dest/include ${RIME_ROOT}/.boost/dest/lib
  mkdir -p ${RIME_ROOT}/.boost/dest-device/include ${RIME_ROOT}/.boost/dest-device/lib
  # Locate the Boost headers dir (the directory directly containing
  # version.hpp). The layout varies between boost-iosx versions: it may be
  # frameworks/Headers/boost/boost (headers subdir of the copied source
  # tree), frameworks/Headers/boost (headers placed directly), or the
  # source tree boost/boost. Copy it to include/ as include/boost/.
  BOOST_HEADERS=""
  for cand in \
    "${RIME_ROOT}/boost-iosx/frameworks/Headers/boost/boost" \
    "${RIME_ROOT}/boost-iosx/frameworks/Headers/boost" \
    "${RIME_ROOT}/boost-iosx/boost/boost"; do
    if [[ -f "${cand}/version.hpp" ]]; then
      BOOST_HEADERS="${cand}"
      break
    fi
  done
  if [[ -z "${BOOST_HEADERS}" ]]; then
    echo "error: Boost headers not found (looked in frameworks/Headers and boost/)" >&2
    exit 1
  fi
  cp -R "${BOOST_HEADERS}" "${RIME_ROOT}/.boost/dest/include/"
  cp -R "${BOOST_HEADERS}" "${RIME_ROOT}/.boost/dest-device/include/"
  for lib in atomic filesystem regex; do
    # Simulator slice: the boost build follows the host arch (HOST_ARC).
    # On Apple Silicon hosts it produces ios-arm64-simulator; on Intel
    # hosts ios-x86_64-simulator; if both were built, the fat
    # ios-arm64_x86_64-simulator. Pick whichever slice actually exists.
    SIM_SLICE=""
    for cand in ios-arm64_x86_64-simulator ios-arm64-simulator ios-x86_64-simulator; do
      if [[ -f "${RIME_ROOT}/boost-iosx/frameworks/boost_${lib}.xcframework/${cand}/libboost_${lib}.a" ]]; then
        SIM_SLICE="${cand}"
        break
      fi
    done
    if [[ -z "${SIM_SLICE}" ]]; then
      echo "error: no iOS simulator slice found for boost_${lib}" >&2
      exit 1
    fi
    # Simulator prefix gets the simulator slice; device prefix gets the
    # device slice. Copy, do NOT lipo (lipo refuses two arm64 slices).
    cp -f ${RIME_ROOT}/boost-iosx/frameworks/boost_${lib}.xcframework/${SIM_SLICE}/libboost_${lib}.a \
      ${RIME_ROOT}/.boost/dest/lib/libboost_${lib}.a
    cp -f ${RIME_ROOT}/boost-iosx/frameworks/boost_${lib}.xcframework/ios-arm64/libboost_${lib}.a \
      ${RIME_ROOT}/.boost/dest-device/lib/libboost_${lib}.a
  done
fi
export BOOST_ROOT=$RIME_ROOT/.boost/dest
make xcode/ios/deps

# PLATFORM value means
# OS64: to build for iOS (arm64 only)
# OS64COMBINED: to build for iOS & iOS Simulator (FAT lib) (arm64, x86_64)
# SIMULATOR64: to build for iOS simulator 64 bit (x86_64)
# SIMULATORARM64: to build for iOS simulator 64 bit (arm64)
# MAC: to build for macOS (x86_64)
# (fork note, 2026-11-25): use SIMULATORARM64, not SIMULATOR64. The boost
# xcframework built on Apple Silicon hosts only has an arm64 simulator
# slice (boost-iosx expands `iossim` to `iossim-$HOST_ARC`), so there is
# no x86_64 simulator Boost lib for a SIMULATOR64 (x86_64) librime build
# to link against. Apple Silicon is the modern simulator target.
export PLATFORM=SIMULATORARM64

# temp save *.a
rm -rf ${RIME_ROOT}/lib && mkdir -p ${RIME_ROOT}/lib ${RIME_ROOT}/lib/headers
cp ${RIME_ROOT}/librime/src/*.h ${RIME_ROOT}/lib/headers

# librime build: iOS simulator 64 bit (arm64)
rm -rf ${RIME_ROOT}/librime/build ${RIME_ROOT}/librime/dist
make xcode/ios/dist
cp -f ${RIME_ROOT}/librime/dist/lib/librime.a ${RIME_ROOT}/lib/librime_simulator_arm64.a
# cp -f ${RIME_ROOT}/librime/build/plugins/lua/rime.build/Release/rime-lua-objs.build/librime-lua-objs.a ${RIME_ROOT}/lib/librime_lua_x86_64.a

# librime build: arm64
export PLATFORM=OS64
# (fork note): point BOOST_ROOT at the device prefix for this build.
# The simulator prefix (.boost/dest) holds arm64-simulator libs; the
# device build needs the arm64-device libs in .boost/dest-device.
export BOOST_ROOT=$RIME_ROOT/.boost/dest-device
rm -rf ${RIME_ROOT}/librime/build ${RIME_ROOT}/librime/dist
make xcode/ios/dist
cp -f ${RIME_ROOT}/librime/dist/lib/librime.a ${RIME_ROOT}/lib/librime_arm64.a
# cp -f ${RIME_ROOT}/librime/build/plugins/lua/rime.build/Release/rime-lua-objs.build/librime-lua-objs.a ${RIME_ROOT}/lib/librime_lua_arm64.a

# transform *.a to xcframework
rm -rf ${RIME_ROOT}/Frameworks/librime.xcframework
xcodebuild -create-xcframework \
 -library ${RIME_ROOT}/lib/librime_simulator_arm64.a -headers ${RIME_ROOT}/lib/headers \
 -library ${RIME_ROOT}/lib/librime_arm64.a -headers ${RIME_ROOT}/lib/headers \
 -output ${RIME_ROOT}/Frameworks/librime.xcframework

# rm -rf ${RIME_ROOT}/Frameworks/librime-lua.xcframework
# xcodebuild -create-xcframework \
#  -library ${RIME_ROOT}/lib/librime_lua_x86_64.a \
#  -library ${RIME_ROOT}/lib/librime_lua_arm64.a \
#  -output ${RIME_ROOT}/Frameworks/librime-lua.xcframework

# clean
rm -rf ${RIME_ROOT}/lib/librime*.a

# copy librime dependence lib
cp -f ${RIME_ROOT}/librime/lib/*.a ${RIME_ROOT}/lib

files=("libglog" "libleveldb" "libmarisa" "libopencc" "libyaml-cpp")
for file in ${files[@]}
do
    echo "file = ${file}"

    # 拆分模拟器编译文件
    rm -rf $RIME_ROOT/lib/${file}_x86.a
    lipo $RIME_ROOT/lib/${file}.a \
         -thin x86_64 \
         -output $RIME_ROOT/lib/${file}_x86.a

    rm -rf $RIME_ROOT/lib/${file}_arm64.a
    lipo $RIME_ROOT/lib/${file}.a \
         -thin arm64 \
         -output $RIME_ROOT/lib/${file}_arm64.a

    rm -rf ${RIME_ROOT}/Frameworks/${file}.xcframework
    xcodebuild -create-xcframework \
    -library ${RIME_ROOT}/lib/${file}_x86.a \
    -library ${RIME_ROOT}/lib/${file}_arm64.a \
    -output ${RIME_ROOT}/Frameworks/${file}.xcframework
done

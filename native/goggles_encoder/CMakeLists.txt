# Goggles video encoder. One H.264 backend is compiled in, chosen by the target
# platform:
#
#   macOS    VideoToolbox          (system frameworks)
#   Windows  Media Foundation      (system libraries)
#   Linux    VAAPI through libva   (needs the libva development files; without
#                                   them the encoder still builds and reports
#                                   itself unavailable at run time)
#
# This directory is configured in one of two ways:
#
#   As a plugin of the client engine. scripts/build-lovr.sh lists it in
#   LOVR_PLUGINS for the client only; LÖVR's build supplies the Lua headers and
#   library and places the `goggles_encoder` module next to the executable,
#   where `require 'goggles_encoder'` finds it. The headless server never
#   lists it.
#
#   On its own, by scripts/build-goggles-encoder.sh, to build and run the
#   native tests. Nothing is installed and Lua is not needed.
cmake_minimum_required(VERSION 3.16...4.0)
project(goggles_encoder C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_VISIBILITY_PRESET hidden)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# Everything that does not touch an operating system encoder. The unit tests
# link this directly.
add_library(goggles_encoder_core STATIC
  src/h264_headers.c
  src/h264_nal.c
  src/pixel_convert.c
  src/rtp_h264.c
  src/udp_sender.c
)
target_include_directories(goggles_encoder_core PUBLIC include src)

set(backend_source src/backend_unavailable.c)
set(backend_libraries "")
set(unavailable_reason "")

if(APPLE)
  set(backend_source src/backend_videotoolbox.c)
  set(backend_libraries
    "-framework VideoToolbox" "-framework CoreMedia" "-framework CoreVideo"
    "-framework CoreFoundation")
elseif(WIN32)
  set(backend_source src/backend_media_foundation.c)
  set(backend_libraries mfplat mfuuid ole32 oleaut32 uuid strmiids)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
  find_package(PkgConfig)
  if(PkgConfig_FOUND)
    pkg_check_modules(LIBVA IMPORTED_TARGET libva libva-drm)
  endif()
  if(LIBVA_FOUND)
    set(backend_source src/backend_vaapi.c)
    set(backend_libraries PkgConfig::LIBVA)
  else()
    set(unavailable_reason
      "this build has no H.264 encoder: it was compiled without the libva development files")
    message(WARNING
      "libva and libva-drm were not found: the goggles encoder is built without "
      "an H.264 encoder and will report itself unavailable. Install the libva "
      "development package (libva-dev) and build again to enable it.")
  endif()
else()
  set(unavailable_reason "no H.264 encoder is available for this operating system")
endif()

# The session and the platform encoder behind the C interface in
# include/goggles_encoder.h. The plugin and the loopback test both link it.
add_library(goggles_encoder_session STATIC src/session.c ${backend_source})
target_compile_definitions(goggles_encoder_session PRIVATE
  "GE_UNAVAILABLE_REASON=\"${unavailable_reason}\"")
target_link_libraries(goggles_encoder_session PUBLIC goggles_encoder_core ${backend_libraries})

if(WIN32)
  target_link_libraries(goggles_encoder_core PUBLIC ws2_32)
else()
  find_package(Threads REQUIRED)
  target_link_libraries(goggles_encoder_core PUBLIC Threads::Threads m)
endif()

if(MSVC)
  target_compile_options(goggles_encoder_core PRIVATE /W4)
  target_compile_options(goggles_encoder_session PRIVATE /W4)
  target_compile_definitions(goggles_encoder_core PUBLIC _CRT_SECURE_NO_WARNINGS)
else()
  target_compile_options(goggles_encoder_core PRIVATE -Wall -Wextra)
  target_compile_options(goggles_encoder_session PRIVATE -Wall -Wextra)
endif()

if(LOVR)
  # The Lua module. LÖVR adds the Lua include path and library to the targets
  # named in LOVR_PLUGIN_TARGETS and copies them next to the executable; it
  # links with the plain signature, so this target must use it too.
  add_library(goggles_encoder MODULE src/lua_goggles_encoder.c)
  target_link_libraries(goggles_encoder goggles_encoder_session)
  # The same module name on every platform: `require 'goggles_encoder'`.
  set_target_properties(goggles_encoder PROPERTIES PREFIX "" OUTPUT_NAME "goggles_encoder")
  if(MSVC)
    target_compile_options(goggles_encoder PRIVATE /W4)
  else()
    target_compile_options(goggles_encoder PRIVATE -Wall -Wextra)
  endif()
  set(LOVR_PLUGIN_TARGETS goggles_encoder)
else()
  include(CTest)

  add_executable(goggles_encoder_unit tests/unit.c)
  target_link_libraries(goggles_encoder_unit PRIVATE goggles_encoder_core)
  add_test(NAME unit COMMAND goggles_encoder_unit)

  # Encodes synthetic frames with the real encoder and receives the stream on
  # a local socket. Exits with the skip code where no encoder can be opened.
  add_executable(goggles_encoder_loopback tests/loopback.c)
  target_link_libraries(goggles_encoder_loopback PRIVATE goggles_encoder_session)
  # macOS always has an encoder, so a failure to open one there is an error.
  if(APPLE)
    add_test(NAME loopback COMMAND goggles_encoder_loopback --require)
  else()
    add_test(NAME loopback COMMAND goggles_encoder_loopback)
  endif()
  set_tests_properties(loopback PROPERTIES SKIP_RETURN_CODE 77)
endif()

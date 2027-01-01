# Injected into the vendored LÖVR project by scripts/build-lovr.sh for the
# trimmed server build (via CMAKE_PROJECT_lovr_INCLUDE), so the submodule stays
# unmodified.
#
# LÖVR v0.19.1 only includes data/modelData.h in src/api/api.c when the graphics
# module is enabled, yet luax_readmesh in that file uses ModelData either way.
# With LOVR_ENABLE_GRAPHICS=OFF the file therefore fails to compile. Force the
# header into that one translation unit; it is guarded by #pragma once, so this
# stays correct if a later LÖVR release includes it unconditionally.
#
# The call is deferred because this file runs at project(), before the lovr
# target exists.

function(fpv_include_model_data_header)
  if(MSVC)
    set(force_include_flag "/FI")
  else()
    set(force_include_flag "-include")
  endif()
  set_property(
    SOURCE "${PROJECT_SOURCE_DIR}/src/api/api.c"
    TARGET_DIRECTORY lovr
    APPEND PROPERTY COMPILE_OPTIONS
    "${force_include_flag}" "${PROJECT_SOURCE_DIR}/src/modules/data/modelData.h"
  )
endfunction()

cmake_language(DEFER CALL fpv_include_model_data_header)

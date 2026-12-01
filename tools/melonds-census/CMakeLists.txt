cmake_minimum_required(VERSION 3.16)
project(melonds_census CXX C)

set(MELONDS_DIR "" CACHE PATH "Patched melonDS source tree")
set(BUILD_QT_SDL OFF CACHE BOOL "" FORCE)
set(ENABLE_JIT OFF CACHE BOOL "" FORCE)
set(ENABLE_OGLRENDERER OFF CACHE BOOL "" FORCE)
set(ENABLE_GDBSTUB OFF CACHE BOOL "" FORCE)
set(ENABLE_LTO_RELEASE OFF CACHE BOOL "" FORCE)
# DS-verified rules not yet in the RTL (ds-rules.patch): on in the census build
add_compile_definitions(DS_RULE_TOON DS_RULE_HILITE DS_RULE_LIN17 DS_RULE_LINZ DS_RULE_YPERSP DS_RULE_XPERSP16 DS_RULE_AACOV DS_RULE_AAYCOV DS_RULE_TEXRND DS_RULE_ZFACE DS_RULE_TEX4X4 DS_RULE_SPU_CAPTURE DS_RULE_SPU_CAP8 DS_RULE_SPU_CAPSRC DS_RULE_GXTIME DS_RULE_GXLOAD DS_RULE_GXCLIP DS_RULE_TMRFREE DS_RULE_TMRCNT)
# The DS clipper rules R213-R215 (ds-rules-geom.patch). CENSUS_MELONDS_CLIP: melonDS's own clipping instead, what
# gpu3d_gxeng does since the playability-first relax (docs/plan-next.md section 18; DS_STRIPCLIP/FARREJ/CLIPRED 0):
# tb_geom's reference (build.sh MELONDS_CLIP=1 -> build/census-melonds-mclip, sim/gpu3d/geom.mk GEOM_DSCLIP 0)
option(CENSUS_MELONDS_CLIP "melonDS's clipping, without DS_RULE_STRIPCLIP/FARREJ/CLIPRED" OFF)
if(NOT CENSUS_MELONDS_CLIP)
    add_compile_definitions(DS_RULE_STRIPCLIP DS_RULE_FARREJ DS_RULE_CLIPRED)
endif()
# Bounded OBJ work follows DS runs38--40; stock builds suppress the patch.
add_compile_definitions(DS_RULE_OBJWORK)
add_subdirectory(${MELONDS_DIR} melonDS)
# Keep identity in the linked core; stale/partial archives must fail CLI guards.
target_sources(core PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/CensusRuleMode.cpp)

add_executable(census census.cpp export_state.cpp platform.cpp)
target_compile_features(census PRIVATE cxx_std_17)
target_link_libraries(census PRIVATE core)
target_include_directories(census PRIVATE ${CMAKE_SOURCE_DIR}/../../sim/gpu2d ${CMAKE_SOURCE_DIR}/../../sim/sound)

add_executable(gx2scene gx2scene.cpp platform.cpp)
target_compile_features(gx2scene PRIVATE cxx_std_17)
target_link_libraries(gx2scene PRIVATE core)

add_executable(gxstats gxstats.cpp platform.cpp)
target_compile_features(gxstats PRIVATE cxx_std_17)
target_link_libraries(gxstats PRIVATE core)

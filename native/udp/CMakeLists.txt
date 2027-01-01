# The `udp` Lua module: datagram sockets with broadcast, used for LAN discovery
# (src/net/discovery.lua). Built as a LÖVR plugin: scripts/build-lovr.sh lists
# this directory in LOVR_PLUGINS for the client and the server engine alike,
# and LÖVR's build supplies the Lua headers and library and places the module
# next to the executable, where `require 'udp'` finds it.
cmake_minimum_required(VERSION 3.5...4.0)
project(fpv-udp C)

add_library(udp MODULE udp.c)
set_target_properties(udp PROPERTIES PREFIX "" OUTPUT_NAME "udp" C_VISIBILITY_PRESET hidden)

if(WIN32)
  target_compile_definitions(udp PRIVATE _CRT_SECURE_NO_WARNINGS)
  target_link_libraries(udp ws2_32)
endif()

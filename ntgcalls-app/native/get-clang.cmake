# Downloads the compiler ntgcalls is built with (Chromium's Clang), using ntgcalls' own script.
#
#   cmake -DNTGCALLS=/path/to/ntgcalls -P get-clang.cmake
cmake_minimum_required(VERSION 3.27)

set(DEPS_DIR "${NTGCALLS}/deps")
set(props_loc "${NTGCALLS}/version.properties")
set(MACOS_ARM64 ON)
set(JUST_INSTALL_CLANG ON)
find_program(Python_EXECUTABLE python3 REQUIRED)

function(GetProperty key result)
    file(READ "${props_loc}" content)
    string(REPLACE "." "\\." key "${key}")
    string(REGEX MATCH "${key}=([^\r\n]*)" _ "${content}")
    set(${result} "${CMAKE_MATCH_1}" PARENT_SCOPE)
endfunction()

include("${NTGCALLS}/cmake/GitUtils.cmake")
include("${NTGCALLS}/cmake/PythonUtils.cmake")
include("${NTGCALLS}/cmake/FindClang.cmake")

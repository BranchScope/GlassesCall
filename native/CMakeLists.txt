# Replaces the CMakeLists.txt of ntgcalls, which knows Windows, Linux, macOS and Android only. native/build.sh copies it
# over a checkout of ntgcalls and passes the folders with the dependencies.
cmake_minimum_required(VERSION 3.27)

# Linking an iPhone executable just to test the compiler would need signing.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

project(ntgcalls_ios VERSION 4.0.0.4 LANGUAGES C CXX OBJCXX)

foreach (required WEBRTC_DIR BOOST_INCLUDE_DIR FFMPEG_DIR)
    if (NOT DEFINED ${required})
        message(FATAL_ERROR "Set ${required}")
    endif ()
endforeach ()

set(DEPS_DIR "${CMAKE_SOURCE_DIR}/deps")
set(props_loc "${CMAKE_SOURCE_DIR}/version.properties")

function(GetProperty key result)
    file(READ "${props_loc}" content)
    string(REPLACE "." "\\." key "${key}")
    string(REGEX MATCH "${key}=([^\r\n]*)" _ "${content}")
    set(${result} "${CMAKE_MATCH_1}" PARENT_SCOPE)
endfunction()

include(cmake/GitUtils.cmake)

# Every configuration downloads two headers again that everything includes, and then everything has to be compiled again.
# Keep what is there; build.sh starts from nothing when a version changes. CMake keeps the original as _GitFile.
macro(GitFile)
    cmake_parse_arguments(KEPT "" "URL;DIRECTORY;OUTPUT_VARIABLE" "" ${ARGN})
    if (NOT KEPT_DIRECTORY OR NOT EXISTS "${KEPT_DIRECTORY}")
        _GitFile(${ARGN})
    endif ()
endmacro()

# libwebrtc.a uses Chromium's C++ library (std::__Cr), so everything that talks to it must use the same headers.
file(READ "${WEBRTC_DIR}/VERSIONS" WEBRTC_DATA)
string(REGEX MATCH "WEBRTC_SRC_THIRD_PARTY_LIBCXX_SRC_COMMIT=([^ \n]+)" _ "${WEBRTC_DATA}")
set(LIBCXX_COMMIT ${CMAKE_MATCH_1})
string(REGEX MATCH "WEBRTC_SRC_THIRD_PARTY_LIBCXXABI_SRC_COMMIT=([^ \n]+)" _ "${WEBRTC_DATA}")
set(LIBCXX_ABI_COMMIT ${CMAKE_MATCH_1})
string(REGEX MATCH "WEBRTC_SRC_BUILDTOOLS_COMMIT=([^ \n]+)" _ "${WEBRTC_DATA}")
set(BUILDTOOLS_COMMIT ${CMAKE_MATCH_1})
set(USE_LIBCXX ON)
set(MACOS ON)
include(cmake/FindLibCXX.cmake)
unset(MACOS)

include(cmake/GenerateE2ETL.cmake)

file(GLOB_RECURSE SOURCES
    "${CMAKE_SOURCE_DIR}/wrtc/src/*.cpp"
    "${CMAKE_SOURCE_DIR}/ntgcalls/src/*.cpp"
)
# Graphics cards, desktop capture and OpenH264. ios/ has the iPhone's version of the last two files.
list(FILTER SOURCES EXCLUDE REGEX "/video_factory/ffmpeg/(av_decoder|codec_type|cuda_devices|dxgi_adapters|ffmpeg|gpu_catalog|hardware_[a-z_]+|hdr_frame_buffer|placebo_mapper|tone_mapper)\\.cpp$")
list(FILTER SOURCES EXCLUDE REGEX "/video_factory/software/(cisco|vlc)/")
list(FILTER SOURCES EXCLUDE REGEX "/media/devices/(desktop_capturer_module|camera_capturer_module)\\.cpp$")
list(FILTER SOURCES EXCLUDE REGEX "/video_factory/video_factory_config\\.cpp$")
list(FILTER SOURCES EXCLUDE REGEX "/media/devices/media_device\\.cpp$")

add_library(ntgcalls_ios STATIC
    ${SOURCES}
    ios/boost_json.cpp
    ios/media_device.cpp
    ios/video_factory_config.mm
    ios/NTGCallEngine.mm
    ios/NTGEchoRemover.mm
)
set_target_properties(ntgcalls_ios PROPERTIES
    C_STANDARD 17
    CXX_STANDARD 20
    OBJCXX_STANDARD 20
    CXX_VISIBILITY_PRESET hidden
    OBJCXX_VISIBILITY_PRESET hidden
    POSITION_INDEPENDENT_CODE ON
)
target_compile_definitions(ntgcalls_ios PRIVATE
    IS_IOS
    WEBRTC_POSIX
    WEBRTC_MAC
    WEBRTC_IOS
    NDEBUG
    BOOST_ALL_NO_LIB
    _LIBCPP_DISABLE_AVAILABILITY
    _LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS
    _LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS
    _LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_EXTENSIVE
    NTG_VERSION="4.0.0rc4-ios"
)
target_compile_options(ntgcalls_ios PRIVATE
    -Wno-unknown-attributes
    -Wno-nullability-completeness
    "$<$<COMPILE_LANGUAGE:OBJCXX>:-fobjc-arc>"
)
target_include_directories(ntgcalls_ios PRIVATE
    ios
    wrtc/include
    ntgcalls/include
)
target_include_directories(ntgcalls_ios SYSTEM PRIVATE
    "${WEBRTC_DIR}/include"
    "${WEBRTC_DIR}/include/third_party/abseil-cpp"
    "${WEBRTC_DIR}/include/third_party/boringssl/src/include"
    "${WEBRTC_DIR}/include/third_party/libyuv/include"
    "${WEBRTC_DIR}/include/third_party/opus/src/include"
    "${WEBRTC_DIR}/include/third_party/zlib"
    "${WEBRTC_DIR}/include/sdk/objc"
    "${WEBRTC_DIR}/include/sdk/objc/base"
    "${WEBRTC_DIR}/include/sdk/objc/components/video_codec"
    "${FFMPEG_DIR}/include"
    "${BOOST_INCLUDE_DIR}"
)

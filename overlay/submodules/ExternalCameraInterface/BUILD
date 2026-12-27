load("@rules_cc//cc:objc_library.bzl", "objc_library")

objc_library(
    name = "ExternalCameraInterface",
    enable_modules = True,
    module_name = "ExternalCameraInterface",
    srcs = glob([
        "Sources/*.m",
    ]),
    hdrs = glob([
        "PublicHeaders/**/*.h",
    ]),
    includes = [
        "PublicHeaders",
    ],
    sdk_frameworks = [
        "Foundation",
        "CoreMedia",
    ],
    visibility = [
        "//visibility:public",
    ],
)

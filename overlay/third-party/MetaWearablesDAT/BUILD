load("@build_bazel_rules_apple//apple:apple.bzl", "apple_dynamic_xcframework_import")

# The xcframeworks are downloaded by scripts/prepare-source.sh; they are Meta's and not part of this repository.
apple_dynamic_xcframework_import(
    name = "MWDATCore",
    xcframework_imports = glob(["MWDATCore.xcframework/**"]),
    visibility = ["//visibility:public"],
)

apple_dynamic_xcframework_import(
    name = "MWDATCamera",
    xcframework_imports = glob(["MWDATCamera.xcframework/**"]),
    deps = [":MWDATCore"],
    visibility = ["//visibility:public"],
)

load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Meta's SDK refuses to be imported by code built for anything older than iOS 17.2, and the rest of the app is built
# for iOS 15. Only this module is raised; swiftc uses the last -target it is given.
swift_library(
    name = "RayBanMetaCamera",
    module_name = "RayBanMetaCamera",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = select({
        "@build_bazel_apple_support//constraints:simulator": ["-target", "arm64-apple-ios17.2-simulator"],
        "//conditions:default": ["-target", "arm64-apple-ios17.2"],
    }),
    deps = [
        "//submodules/ExternalCameraInterface:ExternalCameraInterface",
        "//third-party/MetaWearablesDAT:MWDATCore",
        "//third-party/MetaWearablesDAT:MWDATCamera",
    ],
    # Nothing refers to the class by symbol: it is looked up by name.
    alwayslink = True,
    visibility = [
        "//visibility:public",
    ],
)

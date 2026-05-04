"""Tests for the runfiles group describers of the java rules."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("@rules_cc//cc:cc_library.bzl", "cc_library")

# Use Bazel's native initializer supplier, just as py_binary does.
# buildifier: disable=bzl-visibility
load("@rules_python//python/private:py_internal.bzl", "py_internal")
load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")
load("@rules_runfiles_group//runfiles_group:identity_packager.bzl", "RunfilesGroupIdentityInfo", "runfiles_groups_identity_aspect")
load("@rules_runfiles_group//runfiles_group:packager.bzl", "packager")
load("@rules_runfiles_group//runfiles_group:runfiles_group_analysis_test.bzl", "runfiles_group_analysis_test")
load("//java:java_binary.bzl", "java_binary")
load("//java:java_import.bzl", "java_import")
load("//java:java_library.bzl", "java_library")
load("//java:java_test.bzl", "java_test")
load("//java/bazel/rules:runfiles_group_support.bzl", "own_kind")
load("//java/common:java_info.bzl", "JavaInfo")

def _fake_jvm_import_impl(ctx):
    jar = ctx.file.jar
    return [
        DefaultInfo(files = depset([jar]), runfiles = ctx.runfiles(files = [jar])),
        JavaInfo(output_jar = jar, compile_jar = jar),
    ]

# A stand-in for a custom rule that returns the rules_java providers but has no
# runfiles group describer, e.g. rules_jvm_external's jvm_import. The java rules have to
# synthesize a group for such a dependency, or a packager would find no group
# holding its jars.
_fake_jvm_import = rule(
    implementation = _fake_jvm_import_impl,
    attrs = {"jar": attr.label(allow_single_file = True, mandatory = True)},
)

def _helper(rule_fn, name, **kwargs):
    rule_fn(name = name, tags = ["manual"], **kwargs)

def _own_kind_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, "first_party", own_kind(Label("//java/com/example:lib")))

    # Java code Bazel builds from source in another module -- the protobuf
    # runtime, say -- is not the user's own code.
    asserts.equals(env, "third_party", own_kind(Label("@other_repo//:lib")))

    return unittest.end(env)

_own_kind_test = unittest.make(_own_kind_impl)

def _label_str(name):
    """The canonical string form of a target's label, as the test reports it."""
    return str(native.package_relative_label(":" + name))

def runfiles_group_tests(name):
    """Registers the runfiles group tests and a test_suite that bundles them.

    Args:
        name: Name of the generated test_suite; also used as a prefix for the
            individual analysis test targets.
    """
    tests = [
        "own_kind",
        "shared_data",
        "generated_data",
        "described_collection",
        "import_runtime",
        "import_runtime_metadata",
        "neverlink",
        "split_data",
        "foreign_outputs",
        "simple_binary",
        "transitive_deps",
        "runtime_deps",
        "java_import",
        "java_import_weight",
        "with_data",
        "library_with_data",
        "foreign_java_dep",
        "genrule_runtime_dep",
        "jar_file_runtime_dep",
        "native_libraries",
        "transitive_data",
        "java_test",
        "group_ordering",
        "merge_to_limit",
    ]

    _own_kind_test(name = name + "/own_kind")
    tests.extend(_test_initializers(name))
    _test_foreign_outputs(name + "/foreign_outputs")
    _test_split_data(name + "/split_data")
    _test_neverlink(name + "/neverlink")
    _test_shared_data(name + "/shared_data")
    _test_generated_data(name + "/generated_data")
    _test_described_collection(name + "/described_collection")
    _test_import_runtime(name + "/import_runtime")
    _test_import_runtime_metadata(name + "/import_runtime_metadata")
    _test_simple_binary(name + "/simple_binary")
    _test_binary_with_transitive_deps(name + "/transitive_deps")
    _test_binary_with_runtime_deps(name + "/runtime_deps")
    _test_binary_with_java_import(name + "/java_import")
    _test_binary_with_java_import_weight(name + "/java_import_weight")
    _test_binary_with_data(name + "/with_data")
    _test_library_with_data(name + "/library_with_data")
    _test_binary_with_foreign_java_dep(name + "/foreign_java_dep")
    _test_binary_with_genrule_runtime_dep(name + "/genrule_runtime_dep")
    _test_binary_with_jar_file_runtime_dep(name + "/jar_file_runtime_dep")
    _test_binary_with_native_libraries(name + "/native_libraries")
    _test_binary_with_transitive_data(name + "/transitive_data")
    _test_java_test_rule(name + "/java_test")
    _test_binary_group_ordering(name + "/group_ordering")
    _test_merge_to_limit(name + "/merge_to_limit")

    native.test_suite(
        name = name,
        tests = [name + "/" + test for test in tests],
    )

def _test_simple_binary(name):
    _helper(java_library, name + "_lib", srcs = ["java/A.java"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_lib"],
    )

    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        expected_executable_group = _label_str(name + "_bin"),
    )

def _test_binary_with_transitive_deps(name):
    _helper(java_library, name + "_leaf", srcs = ["java/A.java"])
    _helper(java_library, name + "_mid", srcs = ["java/B.java"], deps = [name + "_leaf"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "B",
        runtime_deps = [name + "_mid"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_runtime_deps(name):
    _helper(java_library, name + "_compile_dep", srcs = ["java/A.java"])
    _helper(java_library, name + "_runtime_dep", srcs = ["java/B.java"])
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        deps = [name + "_compile_dep"],
        runtime_deps = [name + "_runtime_dep"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_java_import(name):
    _helper(
        java_import,
        name + "_imported",
        jars = ["B.jar"],
    )
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_imported"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_java_import_weight(name):
    _helper(
        java_import,
        name + "_imported",
        jars = ["B.jar"],
        runfiles_weight = 42,
    )
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_imported"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_data(name):
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], data = ["java/A.java"])
    _helper(native.genrule, name + "_generate", outs = [name + ".txt"], cmd = "touch $@")
    _helper(native.filegroup, name + "_resources", srcs = ["java/B.java", "java/Main.java"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_lib"],
        # The source file is shared with the library. Select the generated
        # output directly and keep the filegroup opaque.
        data = ["java/A.java", name + ".txt", name + "_resources"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        expected_group_names = [
            "rules_java#java_runtime",
            _label_str("java/A.java"),
            _label_str(name + ".txt"),
            _label_str(name + "_lib"),
            _label_str(name + "_resources"),
            _label_str(name + "_bin"),
        ],
    )

def _test_library_with_data(name):
    # A library's data files land in the binary's runfiles through
    # collect_default, so the library has to put them in a group of their own.
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], data = ["java/A.java"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_lib"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_foreign_java_dep(name):
    _helper(_fake_jvm_import, name + "_foreign", jar = "B.jar")
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_foreign"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_genrule_runtime_dep(name):
    # A runtime_deps entry without JavaInfo has its .jar outputs put on the
    # runtime classpath as legacy jars.
    native.genrule(
        name = name + "_gen",
        outs = [name + "_gen.jar"],
        cmd = "",
        tags = ["manual"],
    )
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        runtime_deps = [name + "_gen"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_jar_file_runtime_dep(name):
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        runtime_deps = ["B.jar"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_native_libraries(name):
    _helper(cc_library, name + "_helper", srcs = ["lib2.so"])
    _helper(cc_binary, name + "_jni.so", srcs = ["lib1.so"], deps = [name + "_helper"])
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], deps = [name + "_jni.so"])
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        runtime_deps = [name + "_lib"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_with_transitive_data(name):
    # Data of a library reached through deps and exports lands in the binary's
    # runfiles.
    _helper(native.filegroup, name + "_data", srcs = ["some.js"])
    _helper(native.filegroup, name + "_extra", srcs = ["some.gss"])
    _helper(java_library, name + "_bundle2", data = [name + "_extra"])
    _helper(java_library, name + "_bundle", data = [name + "_data"], exports = [name + "_bundle2"])
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], deps = [name + "_bundle"])
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        runtime_deps = [name + "_lib"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
    )

def _test_java_test_rule(name):
    _helper(java_library, name + "_lib", srcs = ["java/A.java"])
    _helper(
        java_test,
        name + "_test_bin",
        srcs = ["java/A.java"],
        test_class = "A",
        runtime_deps = [name + "_lib"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_test_bin"],
        overlapping_group_behavior = "error",
    )

def _test_binary_group_ordering(name):
    _helper(java_library, name + "_lib", srcs = ["java/A.java"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [name + "_lib"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        # The java_runtime is at the foundation rank, everything else at the
        # executable rank.
        expected_group_names = [
            "rules_java#java_runtime",
            _label_str(name + "_lib"),
            _label_str(name + "_bin"),
        ],
    )

def _test_merge_to_limit(name):
    _helper(java_library, name + "_lib_a", srcs = ["java/A.java"])
    _helper(java_library, name + "_lib_b", srcs = ["java/B.java"])
    _helper(java_library, name + "_lib_c", srcs = ["java/C.java"])
    _helper(
        java_binary,
        name + "_bin",
        main_class = "A",
        runtime_deps = [
            name + "_lib_a",
            name + "_lib_b",
            name + "_lib_c",
        ],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        max_groups = 4,
        expected_group_count = 4,
    )

def _payload_impl(ctx):
    app = ctx.actions.declare_file(ctx.label.name + ".app")
    metadata = ctx.actions.declare_file(ctx.label.name + ".metadata")
    for f in [app, metadata]:
        ctx.actions.write(f, "", is_executable = True)
    default = ctx.runfiles(files = [app, ctx.file.resource])
    files = depset([app, metadata])
    if ctx.attr.split:
        return [DefaultInfo(
            files = files,
            default_runfiles = default,
            data_runfiles = ctx.runfiles(files = [app], symlinks = {"resource": ctx.file.resource}),
            executable = app,
        )]

    # As in py_binary, the two runfiles views are equivalent but distinct.
    return [DefaultInfo(
        files = files,
        default_runfiles = default,
        data_runfiles = ctx.runfiles(files = [ctx.file.resource, app]),
        executable = app,
    )]

def _describe_payload(target, ctx):
    return describe.node(
        add = [
            describe.entry(name = ctx.label, content = depset([target[DefaultInfo].files_to_run.executable]), merge_affinity = "foreign"),
            describe.entry(name = ctx.rule.attr.resource.label, content = ctx.rule.attr.resource[DefaultInfo].files),
        ],
        executable_group = ctx.label,
    )

_payload_hint = describe.make_describer_rule(describe = _describe_payload)

_payload = rule(
    implementation = _payload_impl,
    executable = True,
    attrs = {
        "resource": attr.label(allow_single_file = True),
        "split": attr.bool(),
        "_aspect_rule_hints": attr.label_list(default = [Label("//test/java/bazel/rules:payload_hint")]),
    },
)

def _test_foreign_outputs(name):
    _payload_hint(name = "payload_hint")
    native.config_setting(
        name = name + "_include_outputs",
        values = {"incompatible_always_include_files_in_data": "true"},
    )
    _helper(_payload, name + "_app", resource = "some.js")
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], data = [name + "_app"])
    _helper(java_import, name + "_import", jars = ["B.jar"], data = [name + "_app"])
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        deps = [name + "_lib"],
        runtime_deps = [name + "_import"],
        data = [name + "_app", "some.js"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        require_describer = True,
        overlapping_group_behavior = "error",
        expected_group_names = [
            "rules_java#java_runtime",
            _label_str(name + "_import"),
            _label_str(name + "_app"),
            _label_str(name + "_lib"),
            _label_str("some.js"),
        ] + select({
            ":" + name + "_include_outputs": ["rules_java#outputs/" + _label_str(name + "_app")],
            "//conditions:default": [],
        }) + [
            _label_str(name + "_bin"),
        ],
    )

def _test_split_data(name):
    _helper(_payload, name + "_app", resource = "some.js", split = True)
    _helper(java_test, name + "_test", test_class = "A", srcs = ["java/A.java"], data = [name + "_app"])
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_test"],
        overlapping_group_behavior = "error",
        require_describer = True,
    )

def _test_neverlink(name):
    _helper(java_import, name + "_import", neverlink = True, jars = ["B.jar"], data = ["some.js"])
    _helper(java_library, name + "_lib", neverlink = True, srcs = ["java/A.java"], data = ["some.gss"])
    _helper(
        java_binary,
        name + "_bin",
        srcs = ["java/Main.java"],
        main_class = "Main",
        deps = [name + "_lib", name + "_import"],
    )
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        expected_group_names = ["rules_java#java_runtime", _label_str(name + "_bin")],
    )

def _test_import_runtime(name):
    _helper(java_import, name + "_leaf", jars = ["A.jar"], data = ["some.js"])
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], deps = [name + "_leaf"])
    _helper(java_import, name + "_import", jars = ["B.jar"], runtime_deps = [name + "_lib"])
    _helper(java_binary, name + "_bin", main_class = "A", runtime_deps = [name + "_import"])
    _helper(java_binary, name + "_data", main_class = "A", data = [name + "_import"])
    _helper(java_binary, name + "_diamond", main_class = "A", runtime_deps = [name + "_import", name + "_lib"])
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin", name + "_data", name + "_diamond"],
        overlapping_group_behavior = "error",
        require_describer = True,
    )

def _import_runtime_metadata_impl(ctx):
    env = unittest.begin(ctx)
    for root in ctx.attr.roots:
        result = packager.finalize(ctx, root[RunfilesGroupIdentityInfo], packager.IDENTITY_OPS)
        groups = [g for g in result.groups if g.name == ctx.attr.jar.label]
        asserts.equals(env, 1, len(groups))
        for group in groups:
            asserts.equals(env, 42, group.weight)
            asserts.equals(env, "third_party", group.kind)
            asserts.equals(env, describe.RANK_SHARED_DEPS, group.rank)
            asserts.equals(env, "rules_java", group.merge_affinity)
            asserts.equals(env, ["A.jar"], [f.basename for f in packager.files(group.handle).to_list()])
    return unittest.end(env)

_import_runtime_metadata_test = unittest.make(
    _import_runtime_metadata_impl,
    attrs = {
        "jar": attr.label(),
        "roots": attr.label_list(aspects = [runfiles_groups_identity_aspect]),
    },
)

def _test_import_runtime_metadata(name):
    # Only the jar passes through runtime_deps of another import. It should
    # carry the same hints as the full import, once even through a diamond.
    _helper(java_import, name + "_jar", jars = ["A.jar"], data = ["some.js"], runfiles_weight = 42)
    _helper(java_import, name + "_import", jars = ["B.jar"], runtime_deps = [name + "_jar"])
    _helper(java_binary, name + "_bin", main_class = "A", runtime_deps = [name + "_import"])
    _helper(java_binary, name + "_diamond", main_class = "A", runtime_deps = [name + "_import", name + "_jar"])
    _import_runtime_metadata_test(name = name, jar = name + "_jar", roots = [name + "_bin", name + "_diamond"])

def _collection_impl(ctx):
    return [DefaultInfo(files = depset(ctx.files.srcs), runfiles = ctx.runfiles(files = ctx.files.srcs))]

_collection = rule(
    implementation = _collection_impl,
    attrs = {"srcs": attr.label_list(allow_files = True)},
)

def _describe_collection(target, _ctx):
    return describe.node(add = [
        describe.entry(name = "foreign#" + f.basename, content = depset([f]), weight = 10)
        for f in target[DefaultInfo].files.to_list()
    ])

_collection_hint = describe.make_describer_rule(describe = _describe_collection)
_described_collection = rule(
    implementation = _collection_impl,
    attrs = {
        "srcs": attr.label_list(allow_files = True),
        "_aspect_rule_hints": attr.label_list(default = [Label("//test/java/bazel/rules:java_collection_hint")]),
    },
)

def _test_described_collection(name):
    _collection_hint(name = "java_collection_hint")
    _helper(_described_collection, name + "_files", srcs = ["some.js", "some.gss"])
    _helper(java_library, name + "_lib", srcs = ["java/A.java"], data = [name + "_files"])
    _helper(java_binary, name + "_bin", main_class = "A", data = [name + "_files"], runtime_deps = [name + "_lib"])
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin"],
        overlapping_group_behavior = "error",
        expected_group_names = [
            "rules_java#java_runtime",
            _label_str(name + "_lib"),
            "foreign#some.gss",
            "foreign#some.js",
            _label_str(name + "_bin"),
        ],
    )

def _test_shared_data(name):
    _helper(native.filegroup, name + "_left", srcs = ["some.js", "some.gss"])
    _helper(native.filegroup, name + "_right", srcs = ["some.js", "java/Main.java"])
    _helper(_collection, name + "_files_a", srcs = ["some.js", "java/A.java"])
    _helper(_collection, name + "_files_b", srcs = ["some.js", "java/B.java"])
    left = [name + "_left", name + "_files_a"]
    right = [name + "_right", name + "_files_b"]
    _helper(java_library, name + "_a", srcs = ["java/A.java"], data = left)
    _helper(java_library, name + "_b", srcs = ["java/B.java"], data = right)
    _helper(java_binary, name + "_direct", main_class = "A", data = left + right)
    _helper(java_binary, name + "_indirect", main_class = "A", runtime_deps = [name + "_b", name + "_a"])
    _helper(java_import, name + "_dep", jars = ["A.jar"], data = ["some.js"])
    _helper(java_import, name + "_import", jars = ["B.jar"], data = ["A.jar"], runtime_deps = [name + "_dep"])
    _helper(java_binary, name + "_jars", main_class = "A", runtime_deps = [name + "_import"])
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_direct", name + "_indirect", name + "_jars"],
        overlapping_group_behavior = "error",
        require_describer = True,
    )

def _test_generated_data(name):
    # The same generated file can enter via its output label on one branch
    # and its generating rule's data runfiles on another.
    output = name + "_first.txt"
    _helper(native.genrule, name + "_gen", outs = [output, name + "_second.txt"], cmd = "touch $(OUTS)")
    _helper(java_library, name + "_file", data = [output])
    _helper(java_library, name + "_rule", data = [name + "_gen"])
    _helper(java_import, name + "_import", jars = ["A.jar"], data = [output])
    _helper(java_binary, name + "_bin", main_class = "A", runtime_deps = [name + "_file", name + "_rule"])
    _helper(java_binary, name + "_reverse", main_class = "A", runtime_deps = [name + "_rule", name + "_import"])
    runfiles_group_analysis_test(
        name = name,
        binaries = [name + "_bin", name + "_reverse"],
        overlapping_group_behavior = "error",
        require_describer = True,
    )

def _with_initializers(ctx, files):
    return py_internal.merge_runfiles_with_generated_inits_empty_files_supplier(ctx = ctx, runfiles = ctx.runfiles(files = files))

def _supplier_impl(ctx):
    if ctx.attr.view == "order":
        # Use two distinct package paths with the same Java string hash.
        # Traversing them in reverse can also reverse the generated names.
        files = [ctx.actions.declare_file(d + "/mod.py") for d in ["Aa", "BB"]]
        for f in files:
            ctx.actions.write(f, "")
        return [DefaultInfo(
            files = depset(files),
            default_runfiles = _with_initializers(ctx, files),
            data_runfiles = _with_initializers(ctx, reversed(files)),
        )]
    jar = ctx.file.jar
    plain = ctx.runfiles(files = [jar])
    synthetic = _with_initializers(ctx, [jar])
    if ctx.attr.view == "opaque":
        return [DefaultInfo(files = depset([jar]), runfiles = synthetic)]
    data_only = ctx.attr.view in ["data", "bytecode"]
    return [
        DefaultInfo(
            files = depset([jar]),
            default_runfiles = plain if data_only else synthetic,
            data_runfiles = synthetic if data_only else plain,
        ),
        JavaInfo(output_jar = jar, compile_jar = jar),
    ]

def _describe_supplier(target, _ctx):
    return describe.node(add = [describe.entry(name = "foreign#bundle", weight = 42, content = target[DefaultInfo].default_runfiles)])

_supplier_hint = describe.make_describer_rule(describe = _describe_supplier)
_supplier = rule(
    implementation = _supplier_impl,
    attrs = {
        "jar": attr.label(allow_single_file = True),
        "view": attr.string(),
        "_aspect_rule_hints": attr.label_list(default = [Label("//test/java/bazel/rules:java_supplier_hint")]),
    },
)

_opaque_supplier = rule(
    implementation = _supplier_impl,
    attrs = {"jar": attr.label(allow_single_file = True), "view": attr.string()},
)

def _initializers_impl(ctx):
    env = unittest.begin(ctx)
    for root in ctx.attr.roots:
        # Evaluate after merging. The jar alone has no synthetic entries.
        result = packager.finalize(ctx, root[RunfilesGroupIdentityInfo], packager.IDENTITY_OPS)
        merged = ctx.runfiles().merge_all([packager.runfiles(ctx, g.handle) for g in result.groups])
        if ctx.attr.expect_bundle:
            group = result.by_name.get("foreign#bundle")
            asserts.equals(env, 42, group.weight if group else None, str(root.label))
        installed = root[DefaultInfo].default_runfiles
        expected = sorted(installed.empty_filenames.to_list())
        asserts.equals(env, ctx.attr.expect_init, ctx.label.package + "/pkg/__init__.py" in expected)
        asserts.equals(env, expected, sorted(merged.empty_filenames.to_list()), str(root.label))
    return unittest.end(env)

_initializers_test = unittest.make(
    _initializers_impl,
    attrs = {
        "expect_init": attr.bool(),
        "expect_bundle": attr.bool(),
        "roots": attr.label_list(aspects = [runfiles_groups_identity_aspect]),
    },
)

def _test_initializers(suite):
    _supplier_hint(name = "java_supplier_hint")
    _helper(native.genrule, suite + "_python", outs = ["pkg/leaf.py"], cmd = "touch $@")
    _helper(native.genrule, suite + "_init", outs = ["pkg/__init__.pyc"], cmd = "touch $@")
    tests = []
    for view in ["opaque", "data", "default", "import", "bytecode", "order"]:
        test = "initializers_" + view
        name = suite + "/" + test
        tests.append(test)
        _helper(_opaque_supplier if view == "opaque" else _supplier, name + "_jar", jar = "A.jar", view = view)
        data = ["pkg/leaf.py"]
        if view == "bytecode":
            data.append("pkg/__init__.pyc")
        if view == "import":
            # java_import takes files-to-build only from runtime_deps.
            _helper(java_import, name + "_lib", jars = ["B.jar"], runtime_deps = [name + "_jar"])
            roots = [name + "_nested"]
        else:
            _helper(java_library, name + "_lib", data = [name + "_jar"])
            _helper(java_binary, name + "_direct", main_class = "A", data = data + [name + "_jar"])
            roots = [name + "_direct", name + "_nested"]
        _helper(java_binary, name + "_nested", main_class = "A", data = data, runtime_deps = [name + "_lib"])
        _initializers_test(name = name, roots = roots, expect_init = view in ["opaque", "data", "order"], expect_bundle = view == "order")
    return tests

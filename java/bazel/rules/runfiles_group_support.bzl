# Copyright 2026 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""
Describes the runfiles groups of the Java rules for rules_runfiles_group.

A packaging rule (a container image or archive rule) walks a binary's graph with
an aspect and asks each target's runfiles group describer what it adds to the
binary's runfiles and which attributes it merges runfiles in from. The Java rules
register the describers below in their `_aspect_rule_hints` attribute.

It uses information visible to the aspect:
JavaInfo, DefaultInfo and the rule's attributes. The JDK, which a binary takes from
the Java runtime toolchain, is merged in from that toolchain, so all binaries
using the same toolchain share one group for it.
"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@rules_runfiles_group//runfiles_group:describe.bzl", "describe")
load("//java/common:java_semantics.bzl", "semantics")
load("//java/common/rules/impl:java_helper.bzl", "helper")
load("//java/private:java_info.bzl", "JavaInfo")

# copybara: default visibility

# Stamped on every group the Java rules produce, so that JVM-shaped groups stay
# together when a packager has to merge groups to fit a layer limit.
MERGE_AFFINITY = "rules_java"

# The named group the java_binary / java_test rules merge in for the JDK. It is
# shared by every binary, so it is named with a string rather than with a Label.
JAVA_RUNTIME_GROUP = "rules_java#java_runtime"

# The toolchain type java_binary and java_test take the JDK from.
JAVA_RUNTIME_TOOLCHAIN_TYPE = Label(semantics.JAVA_RUNTIME_TOOLCHAIN_TYPE)

# Older Bazel releases cannot propagate a packaging aspect to toolchains.
# Only retain the runtime depset there, or the JaCoCo runner under coverage.
CAN_WALK_TOOLCHAINS = bazel_features.rules.supports_toolchains_aspects_star or bazel_features.rules.aspect_propagation_context
JavaRunfilesExtrasInfo = provider("Binary-only inputs for Bazel without toolchain aspects or with coverage enabled.", fields = ["runtime", "coverage_runner"])

# java_runtime does not describe its groups, so its DefaultInfo -- the JDK's
# files -- is synthesized into a group and re-labeled as the JDK's group.
_JAVA_RUNTIME_MERGE_FROM = describe.merge_from(
    toolchain = JAVA_RUNTIME_TOOLCHAIN_TYPE,
    fallback = describe.synthesize(
        name = JAVA_RUNTIME_GROUP,
        kind = "foundation",
        rank = describe.RANK_FOUNDATION,
        do_not_merge = True,
        merge_affinity = MERGE_AFFINITY,
    ),
)

def own_kind(label):
    """Returns the `kind` of the group holding a target's own outputs.

    Only a target in the main repository is first-party. Plenty of Java targets
    Bazel builds from source belong to somebody else -- the protobuf runtime,
    say -- and a packaging rule that selects on `kind` should not have to treat
    those as the user's own code.

    Args:
      label: (Label) The label of the target owning the group.

    Returns:
      (str) One of describe.KINDS.
    """
    return "first_party" if label.repo_name == "" else "third_party"

# Our own libraries always describe default runfiles, even when they have
# classpath-only dependencies. Recognize them in constant time without
# flattening the transitive classpath at every level of a Java graph.
_JavaLibraryRunfilesInfo = provider("Java library with a default-runfiles describer.", fields = [])
JAVA_LIBRARY_RUNFILES = _JavaLibraryRunfilesInfo()

def _has_extra_classpath(dep):
    # A non-executable JVM rule (e.g. kt_jvm_library) may describe its
    # *classpath* in addition to its default runfiles. Equal data and default
    # views do not imply that forwarding those groups is safe. Only the
    # binary installs the extra runtime jars, via _classpath_entries.
    if JavaInfo not in dep or _JavaLibraryRunfilesInfo in dep or _JavaImportRunfilesInfo in dep:
        return False
    info = dep[DefaultInfo]
    jars = dep[JavaInfo].transitive_runtime_jars
    if info.files_to_run.executable or not jars:
        return False
    rf = info.default_runfiles
    files = {f: True for f in rf.files.to_list()} if rf else {}
    for jar in jars.to_list():
        if jar not in files:
            return True
    return False

def _default_runfiles(_ctx, dep):
    # collect_default and explicit merges of runtime_deps and exports
    # install runfiles, not arbitrary default outputs or classpath jars.
    rf = dep[DefaultInfo].default_runfiles
    if rf and (rf.files or rf.symlinks or rf.root_symlinks or rf.empty_filenames):
        return describe.entry(name = dep.label, content = rf)
    return None

def _record_projection(dep, rf, projected):
    if dep.label not in projected:
        if not _has_extra_classpath(dep):
            return False
        projected[dep.label] = struct(info = dep[DefaultInfo], views = [])
    if rf:
        projected[dep.label].views.append(rf)
    return True

def _supplier_owner(ctx, label, info):
    # Never split a tree carrying a synthetic-file supplier. Choose the
    # same name on both sides of a diamond even if only one view has a
    # supplier. Sharing a single resource across libraries is common.
    views = [info.default_runfiles]
    if info.data_runfiles != info.default_runfiles:
        views.append(info.data_runfiles)
    owners = {}
    supplier = False
    for tree in views:
        if not tree:
            continue
        files = tree.files.to_list()
        supplier = supplier or _has_init_supplier(ctx, tree, files)
        owners.update({f.owner or label: True for f in files})
        for links in [tree.symlinks, tree.root_symlinks]:
            owners.update({link.target_file.owner or label: True for link in links.to_list()})
    if not supplier:
        return None
    return owners.keys()[0] if len(owners) == 1 else label

def _project_jvm(ctx, projected, add):
    # Group only the views actually reached. Projected siblings can share
    # files and links through different wrappers, so identify those pieces
    # by artifact owner, just as for the binary's supplemental jars.
    by_owner = {}
    for label, projection in projected.items():
        if not projection.views:
            continue
        rf = describe.union(ctx, projection.views)
        owner = _supplier_owner(ctx, label, projection.info)
        if owner:
            add.append(describe.entry(name = owner, content = rf))
            continue
        for f in rf.files.to_list():
            by_owner.setdefault(f.owner or label, ([], [], []))[0].append(f)
        for i, links in [(1, rf.symlinks), (2, rf.root_symlinks)]:
            for link in links.to_list():
                by_owner.setdefault(link.target_file.owner or label, ([], [], []))[i].append(link)
    for owner, (files, links, roots) in by_owner.items():
        content = ctx.runfiles(files = files, symlinks = depset(links), root_symlinks = depset(roots)) if links or roots else depset(files)
        add.append(describe.entry(name = owner, content = content))

def _inherited_files(ctx, attrs, projected):
    files = []
    for attr in attrs:
        deps = getattr(ctx.rule.attr, attr)
        for dep in deps if type(deps) == "list" else [deps]:
            rf = dep[DefaultInfo].default_runfiles
            _record_projection(dep, rf, projected)
            if rf:
                files.append(rf.files)
    return depset(transitive = files)

def _classpath_entries(target, ctx, inherited, own):
    # Libraries can also be consumed as data. Only binaries install classpath
    # jars missing from default runfiles (raw jars, custom JavaInfo rules and
    # transitive dependencies of java_import.runtime_deps). Compare once at
    # this boundary so a full edge in a diamond keeps its original groups.
    jars = {f: True for f in target[JavaInfo].compilation_info.runtime_classpath.to_list()}
    for files in [own, inherited]:
        for f in files.to_list():
            jars.pop(f, None)
    if jars:
        for dep in ctx.rule.attr.data:
            rf = dep[DefaultInfo].data_runfiles
            if rf:
                for f in rf.files.to_list():
                    jars.pop(f, None)
    by_owner = {}
    for jar in jars:
        by_owner.setdefault(jar.owner or ctx.label, []).append(jar)
    return [describe.entry(
        name = owner,
        content = depset(files),
        kind = own_kind(owner),
        # Budget external classpath jars together before merging the
        # application's executable with a reusable first-party library.
        rank = describe.RANK_SHARED_DEPS if owner.repo_name else describe.RANK_EXECUTABLE,
        merge_affinity = MERGE_AFFINITY,
    ) for owner, files in by_owner.items()]

def _init_probe(ctx, rf, files):
    # Bazel exposes the synthetic names for the current tree, but not its
    # supplier. The Python supplier may start producing initializers only
    # when a *later* parent adds another file. Test that behavior with a
    # temporary symlink in a fresh directory, never returned to a packager.
    links = rf.symlinks.to_list()
    if files:
        target = files[0]
    elif links or rf.root_symlinks:
        target = (links or rf.root_symlinks.to_list())[0].target_file
    else:
        return None
    roots = {f.short_path.partition("/")[0]: True for f in files}
    roots.update({link.path.partition("/")[0]: True for link in links})
    directory = "_rules_java_probe"
    for i in range(len(roots)):
        if directory not in roots:
            break
        directory = "_rules_java_probe_" + str(i)
    return ctx.runfiles(symlinks = {directory + "/module.py": target})

def _has_init_supplier(ctx, rf, files):
    if rf.empty_filenames:
        return True
    probe = _init_probe(ctx, rf, files)
    return bool(probe and rf.merge(probe).empty_filenames)

def _same_runfiles(ctx, a, b):
    # Some producers (including py_binary) construct equivalent data and
    # default views separately. Preserve their child groups in that case.
    if a == b:
        return True
    if not a or not b:
        return False
    files = a.files.to_list()
    if {f: True for f in files} != {f: True for f in b.files.to_list()}:
        return False
    for left, right in [(a.symlinks, b.symlinks), (a.root_symlinks, b.root_symlinks)]:
        if [(s.path, s.target_file) for s in left.to_list()] != [(s.path, s.target_file) for s in right.to_list()]:
            return False
    left_names, right_names = a.empty_filenames, b.empty_filenames
    if left_names or right_names:
        # Synthetic names have no target or precedence. Their enumeration
        # order can differ even when the two trees are equivalent.
        return {p: True for p in left_names.to_list()} == {p: True for p in right_names.to_list()}
    probe = _init_probe(ctx, a, files)
    return not probe or bool(a.merge(probe).empty_filenames) == bool(b.merge(probe).empty_filenames)

def _source_collection(ctx, dep, info, rf):
    # A pure collection returns other targets' files as both outputs and
    # runfiles. It might have its own describer, so only specialize fallback.
    if info.files_to_run.executable or JavaInfo in dep or rf.symlinks or rf.root_symlinks:
        return False
    files = rf.files.to_list()
    if any([f.owner == dep.label for f in files]):
        return False
    return {f: True for f in files} == {f: True for f in info.files.to_list()} and not _has_init_supplier(ctx, rf, files)

def _data_spec(target, ctx, add, inherited, binary, projected_jvm):
    # collect_default uses *data* runfiles for data, plus files-to-build
    # depending on --incompatible_always_include_files_in_data. Prefer files
    # already claimed by full edges over any extra files-to-build.
    claimed = {f: True for f in inherited.to_list()}
    for entry in add:
        claimed.update({f: True for f in entry.content.to_list()})

    outputs = {}
    complete = {}
    collections = {}
    for dep in ctx.rule.attr.data:
        info = dep[DefaultInfo]
        rf = info.data_runfiles
        if _record_projection(dep, rf, projected_jvm):
            if rf:
                claimed.update({f: True for f in rf.files.to_list()})
        elif rf and (rf.files or rf.symlinks or rf.root_symlinks or rf.empty_filenames) and _same_runfiles(ctx, rf, info.default_runfiles):
            complete[dep.label] = dep
            if _source_collection(ctx, dep, info, rf):
                collections[dep.label] = rf.files
            else:
                claimed.update({f: True for f in rf.files.to_list()})
        for f in info.files.to_list():
            # A file target exposes the file itself as its executable. Match
            # the owner used by file-only projections below so that a sibling
            # naming the generating rule doesn't claim the same output twice.
            label = dep.label
            if label in projected_jvm or (not binary and label not in complete and f == info.files_to_run.executable):
                label = f.owner or label
            outputs.setdefault(f, label)

    # A fallback can return only one group. Use a common identity for
    # undescribed source collections on libraries so overlapping pieces
    # meet across siblings. Direct binary collections keep their labels.
    opaque = {}
    for label, files in collections.items():
        unique = [f for f in files.to_list() if f not in claimed]
        claimed.update({f: True for f in unique})
        if unique:
            opaque[label] = describe.entry(
                name = label if binary else "rules_java#source_collections",
                content = depset(unique),
            )

    # A filegroup or a target with separate data_runfiles can install a
    # different view. Deduplicate only identical files. Distinct artifacts
    # and links claiming the same destination must remain visible.
    projections = {}
    by_owner = {}
    for dep in ctx.rule.attr.data:
        if dep.label in complete or dep.label in projections or dep.label in projected_jvm:
            continue
        rf = dep[DefaultInfo].data_runfiles
        if not rf:
            continue
        files = rf.files.to_list()
        unique = [f for f in files if f not in claimed]
        claimed.update({f: True for f in unique})

        # Two libraries can project different filegroups containing the same
        # artifact. Give simple file-only projections a stable producing
        # label so these pieces meet even through separate branches. Keep
        # whole child groups, links and direct binary filegroups intact.
        by_file = not binary and not (rf.symlinks or rf.root_symlinks)
        if (by_file or len(unique) < len(files)) and not _has_init_supplier(ctx, rf, files):
            if by_file:
                for f in unique:
                    by_owner.setdefault(f.owner or dep.label, []).append(f)
                continue
            rf = ctx.runfiles(files = unique, symlinks = rf.symlinks, root_symlinks = rf.root_symlinks)
        if rf.files or rf.symlinks or rf.root_symlinks or rf.empty_filenames:
            projections[dep.label] = describe.entry(name = dep.label, content = rf)

    for owner, files in by_owner.items():
        add.append(describe.entry(name = owner, content = depset(files)))

    # Outputs outside the forwarded groups (e.g. the rest of a published
    # application) get a distinct, stable identity across all Java consumers.
    # Only the parent knows which outputs Bazel actually installed.
    extras = {f: label for f, label in outputs.items() if f not in claimed}
    if extras:
        by_label = {}
        for f in target[DefaultInfo].default_runfiles.files.to_list():
            if f in extras:
                by_label.setdefault(extras[f], []).append(f)
        for label, files in by_label.items():
            # java_import.runtime_deps installs JVM outputs under the
            # dependency label. Match it even through a parallel data edge.
            dep = complete.get(label)
            separate = dep and (JavaInfo not in dep or dep[DefaultInfo].files_to_run.executable)
            name = "rules_java#outputs/" + str(label) if separate else label
            add.append(describe.entry(name = name, content = depset(files)))

    def fallback(_ctx, dep):
        if dep.label in collections:
            return opaque.get(dep.label)
        if dep.label in complete:
            return describe.entry(name = dep.label, content = dep[DefaultInfo].data_runfiles)
        return projections.get(dep.label)

    def described(_ctx, dep):
        return "forward" if dep.label in complete else projections.get(dep.label)

    return describe.merge_from("data", fallback = fallback, on_described = described)

def _java_dep_specs(target, ctx, add, attrs, binary = False, imported = False):
    if getattr(ctx.rule.attr, "srcs", []):
        attrs.append("srcs")
    projected = {}
    inherited = _inherited_files(ctx, attrs, projected)

    def fallback(c, dep):
        return None if dep.label in projected else _default_runfiles(c, dep)

    def described(_ctx, dep):
        return None if dep.label in projected else "forward"

    specs = [describe.merge_from(attr, fallback = fallback, on_described = described) for attr in attrs]
    if binary:
        add.extend(_classpath_entries(target, ctx, inherited, add[0].content))
    if ctx.rule.attr.data:
        if imported:
            inherited = depset(transitive = [inherited] + [d[DefaultInfo].files for d in ctx.rule.attr.runtime_deps])
        specs.append(_data_spec(target, ctx, add, inherited, binary, projected))
    if imported and ctx.rule.attr.runtime_deps:
        specs.append(_import_runtime_spec(ctx, projected, add))
    _project_jvm(ctx, projected, add)
    return specs

def _describe_java_library_runfiles(target, ctx):
    if ctx.rule.attr.neverlink:
        # neverlink libraries do not contribute runfiles to the final binary.
        return describe.node(add = [], merge_from = [])

    # The library's own runfiles are its output class jar.
    add = [describe.entry(
        name = ctx.label,
        content = depset(target[JavaInfo].runtime_output_jars),
        kind = own_kind(ctx.label),
        merge_affinity = MERGE_AFFINITY,
    )]
    specs = _java_dep_specs(target, ctx, add, ["deps", "exports", "runtime_deps"])
    return describe.node(add = add, merge_from = specs)

java_library_runfiles_group_describer = describe.make_describer_rule(
    describe = _describe_java_library_runfiles,
)

# Only an import knows its runfiles_weight. The private marker lets another
# import recognize the files-to-build projection and retain the same metadata.
_JavaImportRunfilesInfo = provider("Java import hints retained through runtime_deps.", fields = ["weight"])
_UNWEIGHTED = _JavaImportRunfilesInfo(weight = 0)

def java_import_metadata(weight):
    """Returns the private hints retained on files-only java_import edges."""
    return _JavaImportRunfilesInfo(weight = weight) if weight > 0 else _UNWEIGHTED

def _import_jars(label, files, weight):
    return describe.entry(
        name = label,
        content = files,
        kind = "third_party",
        rank = describe.RANK_SHARED_DEPS,
        weight = weight if weight > 0 else None,
        merge_affinity = MERGE_AFFINITY,
    )

def _import_runtime_files(_ctx, dep):
    files = dep[DefaultInfo].files
    if _JavaImportRunfilesInfo in dep:
        return _import_jars(dep.label, files, dep[_JavaImportRunfilesInfo].weight)
    return describe.entry(name = dep.label, content = files) if files else None

def _import_runtime_described(ctx, dep):
    # java_import collects only files-to-build on this edge. The binary
    # accounts for transitive runtime jars separately. In particular, don't
    # forward data, links or empty files that the import never installs.
    info = dep[DefaultInfo]
    rf = info.default_runfiles
    if rf and not (rf.symlinks or rf.root_symlinks):
        files = rf.files.to_list()
        if {f: True for f in files} == {f: True for f in info.files.to_list()} and not _has_init_supplier(ctx, rf, files):
            return "forward"
    return _import_runtime_files(ctx, dep)

def _import_runtime_spec(ctx, projected, add):
    # A JVM import can re-export a jar generated by a different target.
    # Use the same artifact owner as other projections of the same jar.
    by_owner = {}
    for dep in ctx.rule.attr.runtime_deps:
        if _record_projection(dep, None, projected):
            for f in dep[DefaultInfo].files.to_list():
                by_owner.setdefault(f.owner or dep.label, []).append(f)
    for owner, files in by_owner.items():
        add.append(describe.entry(name = owner, content = depset(files)))

    def fallback(c, dep):
        return None if dep.label in projected else _import_runtime_files(c, dep)

    def described(c, dep):
        return None if dep.label in projected else _import_runtime_described(c, dep)

    return describe.merge_from("runtime_deps", fallback = fallback, on_described = described)

def _describe_java_import_runfiles(target, ctx):
    if ctx.rule.attr.neverlink:
        return describe.node(add = [], merge_from = [])

    weight = getattr(ctx.rule.attr, "runfiles_weight", 0)
    add = [_import_jars(ctx.label, depset(target[JavaInfo].runtime_output_jars), weight)]
    specs = _java_dep_specs(target, ctx, add, ["deps", "exports"], imported = True)
    return describe.node(add = add, merge_from = specs)

java_import_runfiles_group_describer = describe.make_describer_rule(
    describe = _describe_java_import_runfiles,
)

def _describe_java_binary_runfiles(target, ctx):
    default_info = target[DefaultInfo]
    executable = default_info.files_to_run.executable
    attrs = ["deps", "runtime_deps"]
    if helper.get_test_support(ctx.rule):
        attrs.append("_test_support")
    if helper.filter_launcher_for_target(ctx.rule):
        attrs.append("launcher")
    extras = target[JavaRunfilesExtrasInfo] if JavaRunfilesExtrasInfo in target else None
    own = [default_info.files]
    if extras and extras.coverage_runner:
        own.append(extras.coverage_runner)
    add = [describe.entry(
        name = ctx.label,
        content = depset(transitive = own),
        kind = own_kind(ctx.label),
        rank = describe.RANK_EXECUTABLE,
        merge_affinity = MERGE_AFFINITY,
    )]
    specs = _java_dep_specs(target, ctx, add, attrs, binary = True)
    if executable:
        if CAN_WALK_TOOLCHAINS:
            specs.append(_JAVA_RUNTIME_MERGE_FROM)
        else:
            add.append(describe.entry(
                name = JAVA_RUNTIME_GROUP,
                content = extras.runtime,
                kind = "foundation",
                rank = describe.RANK_FOUNDATION,
                do_not_merge = True,
                merge_affinity = MERGE_AFFINITY,
            ))
    return describe.node(
        add = add,
        merge_from = specs,
        executable_group = ctx.label if executable else None,
    )

java_binary_runfiles_group_describer = describe.make_describer_rule(
    describe = _describe_java_binary_runfiles,
)

def describer_attrs(describer, toolchain_types = []):
    """The private attributes that make a rule describe its runfiles groups.

    Args:
      describer: (Label) The describer target of the rule.
      toolchain_types: (list[Label]) The toolchain types the describer merges
        runfiles in from.

    Returns:
      (dict[str, Attribute]) Attributes to merge into the rule's attrs.
    """
    return {
        "_aspect_rule_hints": attr.label_list(default = [describer] + toolchain_types),
    }

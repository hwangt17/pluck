#!/bin/zsh
# Compiles and runs every Tests/*.swift with the app sources (except App.swift,
# which holds the app's @main). Exits non-zero if any test fails to build or run.
# Tests never touch the general pasteboard; the CLI test compiles Tools/main.swift
# without its pasteboard-writing tail.
set -u
cd "${0:A:h}"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sources=(${(f)"$(ls Sources/*.swift | grep -v '^Sources/App.swift$')"})
sed '/^if CommandLine.arguments.count != 1/,$d' Tools/main.swift > "$out/CLIRender.swift"
failed=()
for test in Tests/*.swift; do
    name=${test:t:r}
    if [[ $name == CLIRenderTests ]]; then inputs=("$out/CLIRender.swift"); else inputs=($sources); fi
    print -- "== $name"
    if ! swiftc -swift-version 5 -parse-as-library $inputs "$test" -o "$out/$name" 2>"$out/$name.log"; then
        grep -E 'error' "$out/$name.log"
        failed+=("$name (build)")
        continue
    fi
    if ! "$out/$name"; then failed+=("$name"); fi
done
if (( ${#failed} )); then
    print -- "FAILED: ${(j:, :)failed}"
    exit 1
fi
print -- "All tests passed"

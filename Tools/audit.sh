#!/bin/zsh
# Compiles the module as Embedded Swift with strict memory safety and warnings as errors, and checks that it never says `unsafe`.
# Usage: Tools/audit.sh [path to swiftc]
set -e
root=${0:A:h:h}
swiftc=${1:-swiftc}
out=$(mktemp -d)
trap "rm -rf '$out'" EXIT
export SDKROOT=${SDKROOT:-$(xcrun --show-sdk-path)}
$swiftc -O -wmo -parse-as-library -swift-version 6 -enable-experimental-feature Embedded -enable-experimental-feature Lifetimes -enable-experimental-feature SafeInteropWrappers \
    -enable-upcoming-feature InternalImportsByDefault -enable-upcoming-feature NonisolatedNonsendingByDefault -strict-memory-safety -warnings-as-errors \
    -I $root/Sources/CParallel -module-name Parallel -emit-module -emit-module-path $out/Parallel.swiftmodule -emit-object -o $out/Parallel.o $root/Sources/Parallel/*.swift
print "Parallel: ok ($(stat -f %z $out/Parallel.o) bytes)"
if sed 's,//.*,,' $root/Sources/Parallel/*.swift | grep -nE '(^|[^a-zA-Z])(unsafe|@safe|@unchecked)([^a-zA-Z]|$)|Unsafe[A-Z][a-zA-Z]*Pointer'; then
    print "contains unsafe code"; exit 1
fi

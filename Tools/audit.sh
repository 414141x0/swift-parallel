#!/bin/zsh
# Compiles the module as Embedded Swift with strict memory safety and warnings as errors, its header with every warning and with bounds safety, and checks
# that it never says `unsafe`. Needs swift-sync: run `swift build` first, or say where it is.
# Usage: Tools/audit.sh [path to swiftc] [path to swift-sync]
set -e
root=${0:A:h:h}
swiftc=${1:-swiftc}
sync=${2:-$root/.build/checkouts/swift-sync}
out=$(mktemp -d)
trap "rm -rf '$out'" EXIT
export SDKROOT=${SDKROOT:-$(xcrun --show-sdk-path)}
print '#include "parallel.h"' > $out/header.c
xcrun clang -target arm64-apple-macos27.0 -std=c17 -O2 -fbounds-safety -ftrivial-auto-var-init=zero -fstack-protector-strong -Wall -Wextra -Werror -Wno-unused-function -I $root/Sources/CParallel -c $out/header.c -o $out/header.o
xcrun clang -target arm64e-apple-macos27.0 -std=c17 -O2 -fptrauth-intrinsics -fptrauth-returns -Wall -Wextra -Werror -Wno-unused-function -I $root/Sources/CParallel -c $out/header.c -o $out/header.o
print "CParallel: ok"
compile() {
    $swiftc -O -wmo -parse-as-library -swift-version 6 -enable-experimental-feature Embedded -enable-experimental-feature Lifetimes \
        -enable-upcoming-feature InternalImportsByDefault -enable-upcoming-feature NonisolatedNonsendingByDefault -strict-memory-safety -warnings-as-errors \
        -I $out -I $root/Sources/CParallel -I $sync/Sources/CSync/include -module-name $1 -emit-module -emit-module-path $out/$1.swiftmodule -emit-object -o $out/$1.o "${@:2}"
    print "$1: ok ($(stat -f %z $out/$1.o) bytes)"
}
compile Sync -Xfrontend -target-cpu -Xfrontend apple-m1 -enable-experimental-feature RawLayout -enable-experimental-feature StaticExclusiveOnly \
    -enable-experimental-feature BuiltinModule -enable-experimental-feature Extern $sync/Sources/Sync/*.swift
compile Parallel $root/Sources/Parallel/*.swift
if sed 's,//.*,,' $root/Sources/Parallel/*.swift | grep -nE '(^|[^a-zA-Z])(unsafe|@safe|@unchecked)([^a-zA-Z]|$)|Unsafe[A-Z][a-zA-Z]*Pointer'; then
    print "contains unsafe code"; exit 1
fi

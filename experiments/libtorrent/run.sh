#!/bin/bash
set -euo pipefail
probe_source=$(cd "$(dirname "$0")" && pwd)
probe_build=$(mktemp -d /tmp/comicviewer-libtorrent.XXXXXX)
trap 'rm -rf "$probe_build"' EXIT
export PKG_CONFIG_PATH="$(brew --prefix libtorrent-rasterbar)/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
read -r -a probe_cflags <<< "$(pkg-config --cflags libtorrent-rasterbar)"
read -r -a probe_libs <<< "$(pkg-config --libs libtorrent-rasterbar)"
clang++ -std=c++20 "${probe_cflags[@]}" -I"$(brew --prefix boost)/include" \
    -I"$(brew --prefix openssl)/include" -c "$probe_source/Probe.cpp" -o "$probe_build/Probe.o"
swiftc -import-objc-header "$probe_source/ProbeBridge.h" "$probe_source/Probe.swift" \
    "$probe_build/Probe.o" "${probe_libs[@]}" -lc++ -o "$probe_build/libtorrent-probe"
"$probe_build/libtorrent-probe" "$probe_build/data"

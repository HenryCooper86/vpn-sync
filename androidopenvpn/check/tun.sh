#!/usr/bin/env bash
# Tries what jni/tun.hpp makes of what a server says, on this computer: androidopenvpn/check/tun.sh     (needs a C++ compiler)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
"${CXX:-c++}" -std=c++20 -Wall -Wextra -Werror -o "$t/tun" "$here/tun.cpp"
"$t/tun"

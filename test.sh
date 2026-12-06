#!/bin/zsh
set -e
cd "${0:A:h}"
mkdir -p build
swiftc -O -swift-version 5 -suppress-warnings -target arm64-apple-macosx15.0 -parse-as-library Lang.swift Core.swift Tests.swift -o build/tests
./build/tests

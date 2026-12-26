#!/usr/bin/env bash
set -euo pipefail
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
source_file=AltStore/Core/Model/DatabaseManager/DatabaseManager.swift
grep -Fq 'try FeaturedOrderWriter.randomize(entity: entity, in: context)' "$source_file"
{ printf 'import CoreData\nimport Foundation\n'; sed -n '/^\/\/ MARK: - Featured order writer$/,/^\/\/ MARK: - End featured order writer$/p' "$source_file"; } > "$d/Writer.swift"
swiftc -swift-version 5 -parse-as-library "$d/Writer.swift" scripts/tests/launch-catalog/LaunchCatalogRegression.swift -o "$d/check"
"$d/check"

python3 scripts/tests/launch-catalog/migration_observer.py

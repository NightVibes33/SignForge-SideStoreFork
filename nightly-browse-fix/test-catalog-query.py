#!/usr/bin/env python3
"""Run the shipping Browse controller's SQL request builder against fixture SQLite data.

Only the controller, model types and visible/category predicates are supplied by the
fixture. The paging, search/source composition, and sort code comes from production.
"""
from pathlib import Path
import re
import subprocess
import sys

here = Path(__file__).resolve().parent
source = (here.parent / "AltStore/Browse/BrowseViewController.swift").read_text()
signature = re.search(r"^    func makeFetchRequest\((?P<args>page: Int|)\) -> NSFetchRequest<NSManagedObjectID>$", source, re.M)
if signature is None:
    raise RuntimeError("Unrecognized shipping Browse query-builder signature")
start = signature.start()
args = "page: index" if signature["args"] else ""
end = source.index("\n    }", start) + len("\n    }")
size = re.search(r"\b(?:private\s+)?let pageSize\s*=\s*(\d+)\b", source)
if size is None:
    raise RuntimeError("Cannot find production Browse page size")
template = (here / "CatalogPagingRegression.swift").read_text()
for token in ("// @PRODUCTION_REQUEST_BUILDER@", "/* @PRODUCTION_PAGE_SIZE@ */", "/* @PRODUCTION_REQUEST_ARGS@ */", "// @PRODUCTION_SCROLL_CURSOR@"):
    if template.count(token) != 1:
        raise RuntimeError("Invalid catalog fixture template: " + token)
script = template.replace("// @PRODUCTION_REQUEST_BUILDER@", source[start:end]).replace("/* @PRODUCTION_PAGE_SIZE@ */", size[1])
script = script.replace("/* @PRODUCTION_REQUEST_ARGS@ */", args)
cursor_start = source.index("struct CatalogScrollCursor<ID: Hashable> {")
cursor_end = source.index("\n}", cursor_start) + len("\n}")
script = script.replace("// @PRODUCTION_SCROLL_CURSOR@", source[cursor_start:cursor_end])
live_start = source.index("nonisolated func existingCatalogIDs(")
live_end = source.index("\n}", live_start) + len("\n}")
assert template.count("// @PRODUCTION_EXISTING_IDS@") == 1
script = script.replace("// @PRODUCTION_EXISTING_IDS@", source[live_start:live_end])
if sys.argv[1:] == ["--generate"]:
    print(script)
else:
    subprocess.run(["swift", "-"], input=script, text=True, check=True, timeout=180)

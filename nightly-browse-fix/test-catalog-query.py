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
signature = "    func makeFetchRequest() -> NSFetchRequest<NSManagedObjectID>"
start = source.index(signature)
end = source.index("\n    }", start) + len("\n    }")
size = re.search(r"\b(?:private\s+)?let pageSize\s*=\s*(\d+)\b", source)
if size is None:
    raise RuntimeError("Cannot find production Browse page size")
template = (here / "CatalogPagingRegression.swift").read_text()
for token in ("// @PRODUCTION_REQUEST_BUILDER@", "/* @PRODUCTION_PAGE_SIZE@ */"):
    if template.count(token) != 1:
        raise RuntimeError("Invalid catalog fixture template: " + token)
script = template.replace("// @PRODUCTION_REQUEST_BUILDER@", source[start:end]).replace("/* @PRODUCTION_PAGE_SIZE@ */", size[1])
if sys.argv[1:] == ["--generate"]:
    print(script)
else:
    subprocess.run(["swift", "-"], input=script, text=True, check=True, timeout=180)

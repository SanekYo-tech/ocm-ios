#!/usr/bin/env python3
"""Extracts the examples of the GFM spec (test/spec.txt of github/cmark-gfm) into a fixture.

    python tools/extract-gfm-examples.py path/to/spec.txt Tests/MarkdownKitTests/Fixtures/GFMSpec.json

    Without the spec file the script downloads
    https://raw.githubusercontent.com/github/cmark-gfm/master/test/spec.txt.

Every example is written with its number (as the HTML rendering of the spec numbers
them, from 1), the section it is in, the extension it belongs to (null for the
CommonMark core), its markdown and the HTML the spec expects. The examples are kept
verbatim, including the final newline the spec's format gives them.
"""

import json
import os
import re
import sys
import urllib.request

SOURCE = "https://raw.githubusercontent.com/github/cmark-gfm/master/test/spec.txt"
PACKAGE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
FENCE = "`" * 32


def load(path):
    if path:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    with urllib.request.urlopen(SOURCE, timeout=60) as response:
        return response.read().decode("utf-8")


def extract(text):
    examples = []
    section = None
    lines = text.split("\n")
    index = 0
    while index < len(lines):
        line = lines[index]
        if line.startswith("## "):
            section = line[3:].strip()
        marker = re.match(r"^%s example(?: (\w+))?$" % re.escape(FENCE), line)
        if not marker:
            index += 1
            continue
        extension = marker.group(1)
        index += 1
        markdown = []
        while lines[index] != ".":
            markdown.append(lines[index])
            index += 1
        index += 1
        html = []
        while not lines[index].startswith(FENCE):
            html.append(lines[index])
            index += 1
        examples.append({
            "example": len(examples) + 1,
            "section": section,
            "extension": extension,
            "markdown": "\n".join(markdown) + "\n",
            "html": "\n".join(html) + "\n",
        })
    return examples


def main():
    spec = load(sys.argv[1] if len(sys.argv) > 1 else None)
    examples = extract(spec)
    target = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        PACKAGE, "Tests", "MarkdownKitTests", "Fixtures", "GFMSpec.json")
    with open(target, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(examples, handle, ensure_ascii=False, indent=1)
        handle.write("\n")
    print("%d examples written to %s" % (len(examples), os.path.relpath(target, PACKAGE)))


if __name__ == "__main__":
    main()

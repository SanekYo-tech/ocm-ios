"""Validates the repository's workflow YAML files and prints their push triggers.

Run in Docker:  docker run --rm -v <repo>:/src:ro python:3.13-slim sh -c "pip install -q pyyaml && python /src/dev/yaml-check.py"
"""
import glob

import yaml

failed = False
for path in sorted(glob.glob("/src/.github/workflows/*.yml")) + ["/src/project.yml"]:
    try:
        data = yaml.safe_load(open(path, encoding="utf-8"))
    except Exception as error:  # noqa: BLE001
        print("FAIL", path, error)
        failed = True
        continue
    name = path.split("/")[-1]
    triggers = data.get(True, data.get("on")) if isinstance(data, dict) else None
    if isinstance(triggers, dict) and "push" in triggers:
        push = triggers["push"] or {}
        print("OK  ", name, "push branches=", push.get("branches"), "paths=", push.get("paths"), "ignore=", push.get("paths-ignore"))
    elif isinstance(triggers, dict) and "workflow_dispatch" in triggers and len(triggers) == 1:
        print("OK  ", name, "manual only")
    else:
        print("OK  ", name, list(triggers) if isinstance(triggers, dict) else triggers)
raise SystemExit(1 if failed else 0)

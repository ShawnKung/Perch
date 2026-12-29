#!/usr/bin/env python3
"""Project a models.dev source archive into a deterministic offline limit catalog."""

import hashlib
import json
import re
import sys
import tarfile
import tomllib
from pathlib import Path
from urllib.parse import urlsplit


def main():
    excluded = re.compile(Path(sys.argv[2]).read_text().strip(), re.IGNORECASE) if len(sys.argv) > 2 else None
    endpoints = {}
    with tarfile.open(sys.argv[1], "r:gz") as archive:
        providers, base_models = {}, {}
        for record in archive:
            path = Path(record.name)
            if not record.isfile() or len(path.parts) < 4 or path.parts[1] not in {"models", "providers"} or path.suffix != ".toml":
                continue
            value = tomllib.loads(archive.extractfile(record).read().decode())
            if path.parts[1] == "models":
                base_models[str(Path(*path.parts[2:]).with_suffix(""))] = value.get("limit", {})
                continue
            entry = providers.setdefault(path.parts[2], {})
            if path.name == "provider.toml":
                entry["api"] = value.get("api", "")
            elif path.parts[3] == "models":
                identifier = str(Path(*path.parts[4:]).with_suffix(""))
                entry.setdefault("models", {})[value.get("id", identifier)] = value
        for entry in providers.values():
            for model, value in entry.get("models", {}).items():
                if excluded and excluded.search(model):
                    continue
                limits = base_models.get(value.get("base_model"), {}) | value.get("limit", {})
                selected = {k: limits[k] for k in ("context", "input", "output") if type(limits.get(k)) is int and limits[k] > 0}
                if not selected.keys() & {"context", "input"}:
                    continue
                urls = [entry.get("api", "")] + [api.get("base_url", "") for api in value.get("api", {}).values() if isinstance(api, dict)]
                for address in urls:
                    url = urlsplit(address)
                    if url.scheme != "https" or not url.hostname or url.username or url.password or url.query or url.fragment or "$" in address:
                        continue
                    key = url.netloc.lower() + url.path.rstrip("/")
                    if excluded and excluded.search(key):
                        continue
                    digest = hashlib.sha256(key.encode()).hexdigest()
                    previous = endpoints.setdefault(digest, {}).setdefault(model, {})
                    for field, limit in selected.items():
                        previous[field] = min(previous.get(field, limit), limit)
    target = Path(__file__).resolve().parents[1] / "assets" / "model-limits.json"
    target.write_text(json.dumps({k: v for k, v in endpoints.items() if v}, sort_keys=True, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    main()

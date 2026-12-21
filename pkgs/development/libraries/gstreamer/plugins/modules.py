"""List the installed modules before assigning Nix output names."""

import json
import sys
from pathlib import Path

modules = {}
for family, path, lib_path in zip(
    ("base", "good", "bad", "ugly"), sys.argv[1::2], sys.argv[2::2], strict=True
):
    root = Path(path) / "lib"
    modules[family] = sorted(
        p.stem.removeprefix("libgst") for p in (root / "gstreamer-1.0").glob("libgst*.so")
    )
    libraries = sorted(
        p.name.removeprefix("libgst").removesuffix("-1.0.so.0")
        for p in (Path(lib_path) / "lib").glob("libgst*-1.0.so.0")
    )
    if libraries:
        modules[family + "Libs"] = libraries

print(json.dumps(modules, indent=2, sort_keys=True))

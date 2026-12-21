"""Generate the element index from the plugins registered by this build."""

import json
import subprocess
import sys


def factories(plugin):
    output = subprocess.check_output(
        ["gst-inspect-1.0", "--plugin", "--print-plugin-auto-install-info", plugin],
        text=True,
    )
    for line in output.splitlines():
        if line.startswith("element-"):
            yield line.removeprefix("element-")


# The core library provides staticelements (bin and pipeline) and ships
# coreelements. Plugins such as typefindfunctions may register no elements.
providers = {}
for plugin in ["staticelements", "coreelements", *sys.argv[1:]]:
    provider = "gstreamer" if plugin in ("staticelements", "coreelements") else plugin
    for factory in factories(plugin):
        if factory in providers:
            sys.exit(f"Duplicate factory {factory}: {providers[factory]} and {provider}")
        providers[factory] = provider

print(json.dumps(providers, indent=2, sort_keys=True))

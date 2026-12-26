"""One request a second to the probe, from outside the cluster, for as long as it runs.

client.py <state file> <web URL> <API URL> [<store URL>]

The state file (JSON, rewritten every second) holds what the store confirmed and
the longest gap between two answers of each target and the number of its last answered request.
"""

import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

path, web, api, store = *sys.argv[1:4], sys.argv[4] if len(sys.argv) > 4 else None
TLS = ssl._create_unverified_context()
state = {"confirmed": [], "requests": 0, "gaps": {}, "failures": {}, "answered": {}}
last = {}
# A client started later never writes the records of an earlier one again.
base = int(time.time())


def ask(name, url, method="GET"):
    try:
        with urllib.request.urlopen(urllib.request.Request(url, method=method), timeout=3, context=TLS if url.startswith("https") else None):
            answered = True
    except urllib.error.HTTPError as error:
        # The API server refuses an anonymous client, and so it answers.
        answered = name == "api" and error.code in (401, 403)
    except OSError:
        answered = False
    now = time.monotonic()
    if answered:
        state["gaps"][name] = max(state["gaps"].get(name, 0), round(now - last.get(name, now), 1))
        last[name] = now
        state["answered"][name] = state["requests"]
    else:
        state["failures"][name] = state["failures"].get(name, 0) + 1
    return answered


while True:
    started = time.monotonic()
    state["requests"] += 1
    ask("web", web)
    ask("api", api)
    if store and ask("store", f"{store}/{base + state['requests']}", "PUT"):
        state["confirmed"].append(base + state["requests"])
    with open(path + ".new", "w", encoding="ascii") as handle:
        json.dump(state, handle)
    os.replace(path + ".new", path)
    time.sleep(max(0, 1 - (time.monotonic() - started)))

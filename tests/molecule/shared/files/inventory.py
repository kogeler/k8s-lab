"""Every object an upgrade must not lose, as `{"<kind> <namespace>/<name>": uid}`.

inventory.py <kubeconfig>

Objects with an owner are their owner's business; Helm's release records and the
gates' own objects come and go.
"""

import json
import re
import subprocess
import sys

KINDS = "namespaces,deployments,statefulsets,daemonsets,services,configmaps,secrets,persistentvolumeclaims,persistentvolumes,customresourcedefinitions"
out = subprocess.run(["kubectl", "--kubeconfig", sys.argv[1], "get", KINDS, "-A", "-o", "json"], check=True, capture_output=True, text=True).stdout
found = {}
for item in json.loads(out)["items"]:
    meta = item["metadata"]
    if meta.get("ownerReferences") or item.get("type") in ("helm.sh/release.v1", "bootstrap.kubernetes.io/token"):
        continue
    if re.search(r"-gate-[abc]($|-)", meta["name"]):
        continue
    found[f"{item['kind']} {meta.get('namespace', '')}/{meta['name']}"] = meta["uid"]
print(json.dumps(found))

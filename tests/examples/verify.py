"""The platform of examples/example-a on the local test host, seen from outside of the cluster.

verify.py check      what is open, what is closed, OpenBao, metrics, logs, Argo CD, budgets, the CA; changes nothing but its own probe
verify.py failures   one Pod at a time taken away: OpenBao, the database, Loki, a vmstorage; what was stored is still there
verify.py watch S    asks every service each second for S seconds, or until it is interrupted, and prints the gaps

Run by `make -C tests/examples verify`. It needs the credentials the example wrote and the test VM.
"""

import base64
import concurrent.futures
import datetime
import functools
import hashlib
import json
import os
import pathlib
import re
import signal
import socket
import ssl
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
EXAMPLE = ROOT / "examples" / os.environ.get("EXAMPLE", "example-a")
CLUSTER = "lab-a"
KUBECONFIG, CA = EXAMPLE / f"credentials/{CLUSTER}.kubeconfig", EXAMPLE / f"credentials/{CLUSTER}-ca.crt"
PROBE = "platform-probe"
PLATFORM = ["traefik-external", "traefik-internal", "cert-manager", "openbao", "external-secrets", "argocd", "victoria-metrics", "exporters", "loki", "alloy", "cnpg-system", "grafana"]
BUDGETS = ["grafana/grafana", "traefik-external/traefik", "traefik-internal/traefik", "victoria-metrics/vmstorage-metrics"]
failed = []


def inputs():
    """The plain strings and numbers of the root's terraform.tfvars."""
    text = (EXAMPLE / f"terraform/clusters/{CLUSTER}/platform/terraform.tfvars").read_text()
    return {k: v.strip('"') for k, v in re.findall(r'(?m)^(\w+) *= *("[^"]*"|\d+)$', text)}


IN = inputs()
DOMAIN, PORT = IN["domain"], int(IN["port"])
HOST = json.loads((EXAMPLE / "credentials/handoff.json").read_text())["lxd_host_address"]
GRAFANA, ARGOCD = f"grafana.{DOMAIN}", f"argocd.{DOMAIN}"


def say(ok, what, detail=""):
    # The end of the line with it: the checks print side by side.
    print(f"{'ok  ' if ok else 'FAIL'} {what}{': ' + str(detail) if detail != '' else ''}\n", end="", flush=True)
    if not ok:
        failed.append(what)


def run(*command, check=True, stdin=None, timeout=600):
    done = subprocess.run([str(c) for c in command], input=stdin, capture_output=True, text=True, timeout=timeout)
    if check and done.returncode:
        raise RuntimeError(f"{' '.join(map(str, command))[:200]}: {done.stderr.strip()[-600:]}")
    return done.stdout


def kubectl(*arguments, **more):
    return run("kubectl", "--kubeconfig", KUBECONFIG, *arguments, **more)


def get(*arguments):
    return json.loads(kubectl("get", *arguments, "-o", "json"))


@functools.cache
def secret(app, name):
    """What `make secret-show` prints."""
    return run(EXAMPLE / "openbao.sh", CLUSTER, "show", app, name).rstrip("\n")


def on_host(command, check=True):
    return run("ssh", "-F", ROOT / "tests/vagrant/debian13/.vagrant/ssh-config", "host", command, check=check)


def outside(*arguments):
    """curl from a client on another network of the outer IPv6 world: the code and the redirect, or what went wrong."""
    quoted = " ".join(f"'{a}'" for a in arguments)
    return on_host(f"sudo ip netns exec k8slab-offlink curl -s -o /dev/null -m 15 -w '%{{http_code}} %{{redirect_url}} %{{errormsg}}' {quoted}", check=False).strip()


# ---- The internal services, through the host's port -----------------------------------

resolve = socket.getaddrinfo
socket.getaddrinfo = lambda host, *rest, **more: resolve(HOST if str(host).endswith("." + DOMAIN) else host, *rest, **more)
TLS = ssl.create_default_context(cafile=str(CA)) if CA.exists() else None


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def ask(name, path="/", data=None, headers=None, tls=TLS, method=None, follow=True, timeout=20):
    """(status, body, final URL or Location); status 0 and the reason when there was no answer."""
    handlers = [urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=tls)] + ([] if follow else [Stay()])
    body = None if data is None else json.dumps(data).encode()
    request = urllib.request.Request(f"https://{name}:{PORT}{path}", data=body, method=method, headers={"Content-Type": "application/json", **(headers or {})})
    try:
        with urllib.request.build_opener(*handlers).open(request, timeout=timeout) as answer:
            return answer.status, answer.read().decode(errors="replace"), answer.url
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode(errors="replace"), error.headers.get("Location", "")
    except (OSError, ssl.SSLError) as error:
        return 0, str(getattr(error, "reason", error)), ""


def basic():
    return {"Authorization": "Basic " + base64.b64encode(f"admin:{secret('grafana', 'admin-password')}".encode()).decode()}


def grafana(path, data=None, **more):
    status, body, _ = ask(GRAFANA, path, data, basic(), **more)
    if status != 200:
        raise RuntimeError(f"Grafana {path[:80]}: {status} {body[:300]}")
    return json.loads(body)


def metrics(query):
    """{labels: value} through Grafana's data source."""
    answer = grafana("/api/datasources/proxy/uid/victoriametrics/api/v1/query?" + urllib.parse.urlencode({"query": query}))
    if answer.get("isPartial"):
        raise RuntimeError(f"partial answer to {query}")
    return [(r["metric"], float(r["value"][1])) for r in answer["data"]["result"]]


def number(query):
    result = metrics(query)
    return result[0][1] if result else 0


def logs(query, minutes=30, limit=1000):
    start = int((time.time() - minutes * 60) * 1e9)
    answer = grafana("/api/datasources/proxy/uid/loki/loki/api/v1/query_range?" + urllib.parse.urlencode({"query": query, "start": start, "limit": limit}))
    return [(stream["stream"], stamp, line) for stream in answer["data"]["result"] for stamp, line in (value[:2] for value in stream["values"])]


def until(what, seconds=180, pause=5):
    """The first true answer of `what`, or its last one."""
    end = time.time() + seconds
    while True:
        try:
            answer = what()
        except (RuntimeError, subprocess.SubprocessError, ValueError) as error:
            answer = None
            print(f"     … {str(error)[:160]}", flush=True)
        if answer or time.time() > end:
            return answer
        time.sleep(pause)


# ---- check ------------------------------------------------------------------------------


def probe():
    line = f"probe-{int(time.time())}-{os.getpid()}"
    closed = ["loki.loki.svc:3100", "vmselect-metrics.victoria-metrics.svc:8481", "vminsert-metrics.victoria-metrics.svc:8480",
              "vmstorage-metrics.victoria-metrics.svc:8482", "grafana-db-rw.grafana.svc:5432", "grafana.grafana.svc:80",
              "argocd-server.argocd.svc:80", "argocd-redis.argocd.svc:6379", "openbao.openbao.svc:8200"]
    run("helm", "--kubeconfig", KUBECONFIG, "uninstall", PROBE, "-n", PROBE, "--ignore-not-found", "--wait")
    # A comma separates values for --set.
    values = json.dumps({"domain": DOMAIN, "line": line, "closed": ",".join(closed)})
    run("helm", "--kubeconfig", KUBECONFIG, "install", PROBE, ROOT / "tests/fixtures/charts/platform-probe", "-n", PROBE, "--create-namespace", "-f", "-", stdin=values)
    kubectl("-n", PROBE, "rollout", "status", "deploy/page", "--timeout=300s")
    return line, closed


def clear():
    run("helm", "--kubeconfig", KUBECONFIG, "uninstall", PROBE, "-n", PROBE, "--wait")
    kubectl("delete", "namespace", PROBE, "--timeout=120s")


def check_access():
    status, body, url = ask(GRAFANA)
    say(status == 200 and url == f"https://{GRAFANA}:{PORT}/login", "Grafana opens, its redirect stays on the port", url or body)
    status, body, _ = ask(GRAFANA, tls=ssl.create_default_context())
    say(status == 0 and "certificate verify failed" in body, "Grafana without the CA is refused by the client", body)
    say(ask(GRAFANA, "/login", {"user": "admin", "password": secret("grafana", "admin-password")})[0] == 200, "Grafana: login")
    status = ask(GRAFANA, "/login", {"user": "admin", "password": "wrong"})[0]
    say(status == 401, "Grafana: a wrong password is refused", status)
    say(ask(ARGOCD)[0] == 200, "Argo CD opens")
    say(ask(ARGOCD, "/api/v1/session", {"username": "admin", "password": secret("argocd", "admin-password")})[0] == 200, "Argo CD: login")
    status = ask(ARGOCD, "/api/v1/session", {"username": "admin", "password": "wrong"})[0]
    say(status == 401, "Argo CD: a wrong password is refused", status)
    status = ask(f"nothing.{DOMAIN}")[0]
    say(status == 404, "an unknown name", status)
    status = ask(f"classless.{DOMAIN}")[0]
    say(status == 404, "an Ingress without a class is not served inside", status)


def public_address():
    return get("-n", "traefik-external", "service", "traefik")["status"]["loadBalancer"]["ingress"][0]["ip"]


def certificate_issuer(command):
    return re.search(r"issuer=(.*)", command) and re.search(r"issuer=(.*)", command).group(1)


def check_public():
    vip = public_address()
    at = lambda name: ("--resolve", f"{name}:443:[{vip}]", "--resolve", f"{name}:80:[{vip}]")
    # Two Traefiks learn of a new Ingress one after the other.
    until(lambda: all(outside("-k", *at("page.example.test"), "https://page.example.test/").startswith("200") for _ in range(5)), 60, 2)
    said = outside(*at("page.example.test"), "http://page.example.test/")
    say(said.startswith("301 https://page.example.test/") or said.startswith("308 https://page.example.test/"), "public: 80 redirects to 443", said)
    said = outside("-k", *at("page.example.test"), "https://page.example.test/")
    say(said.startswith("200"), "public: the page", said)
    seen = on_host(f"sudo ip netns exec k8slab-offlink curl -sk -m 15 --resolve 'page.example.test:443:[{vip}]' -H 'X: y' "
                   "'https://page.example.test/header?key=X-Forwarded-For'", check=False).strip()
    say("2001:db8:43:200::2" in seen, "public: Traefik sees the client's address", seen)
    for name in (GRAFANA, ARGOCD, f"classless.{DOMAIN}"):
        said = outside("-k", *at(name), f"https://{name}/")
        say(said.startswith("404"), f"public: {name} is not served", said)
    for name in ("mistake-grafana.example.test", "mistake-argocd.example.test"):
        said = outside("-k", *at(name), f"https://{name}/")
        say(not said.startswith(("2", "3")), f"public: {name}, an Ingress of the wrong class, gets no answer of the service", said)
    show = "openssl s_client -connect {} -servername {} </dev/null 2>/dev/null | openssl x509 -noout -issuer"
    issuer = on_host("sudo ip netns exec k8slab-offlink " + show.format(f"[{vip}]:443", "x.example.test"), check=False)
    say("TRAEFIK DEFAULT CERT" in issuer, "public: its own default certificate", issuer.strip())
    issuer = run("sh", "-c", show.format(f"{HOST}:{PORT}", GRAFANA))
    say(f"{DOMAIN} CA" in issuer, "internal: a certificate of the cluster's CA", issuer.strip())

    services = [s for s in get("services", "-A")["items"] if s["spec"]["type"] != "ClusterIP"]
    names = sorted(f"{s['metadata']['namespace']}/{s['metadata']['name']}" for s in services)
    say(names == ["traefik-external/traefik", "traefik-internal/traefik"], "no other Service leaves the cluster", names)
    say(not [p for s in services for p in s["spec"]["ports"] if p.get("nodePort")], "no NodePorts")

    machines = json.loads(on_host(f"sudo /snap/bin/lxc list --project {project()} --format json '^{CLUSTER}-'"))
    addresses = [a["address"] for m in machines for name, nic in ((m.get("state") or {}).get("network") or {}).items() for a in nic["addresses"]
                 if a["family"] == "inet6" and a["scope"] == "global" and a["address"].startswith("2001:db8:42:100:") and a["address"] != vip]
    said = {a: outside(f"http://[{a}]:9100/metrics", "--connect-timeout", "4") for a in addresses}
    say(len(said) >= 7 and all(s.startswith("000") for s in said.values()), f"port 9100 is closed on {len(said)} external addresses of the nodes",
        [s for s in said.values() if not s.startswith("000")] or "")


def project():
    return re.search(r'(?m)^k8s_lab_project_name: "(.*)"', (EXAMPLE / "ansible/inventory/group_vars/all.yml").read_text()).group(1)


def check_closed(closed):
    kubectl("-n", PROBE, "wait", "pod/intruder", "--for=jsonpath={.status.phase}=Succeeded", "--timeout=180s")
    said = dict(line.split(" ", 1) for line in kubectl("-n", PROBE, "logs", "intruder").splitlines() if " " in line)
    say(said.pop("page:80", "") == "open", "a Pod of another namespace reaches the page")
    say(sorted(said) == sorted(closed) and "open" not in said.values(), f"and none of {len(closed)} closed doors", {d for d, s in said.items() if s == "open"} or "")


def check_metrics():
    nodes = len(get("nodes")["items"])
    for what, query, want in (("node-exporter", "count(count by (node)(node_uname_info))", nodes), ("kubelet", 'count(up{job="kubelet"} == 1)', nodes),
                              ("cAdvisor", "count(count by (node)(container_memory_working_set_bytes))", nodes), ("API servers", 'count(up{job="apiserver"} == 1)', 3),
                              ("CoreDNS", 'count(up{job="coredns"} == 1)', 2), ("vmstorage", 'count(vm_rows{type="storage/inmemory"}) >= 3', 3),
                              ("Pods by a scrape object of an application", f'count(platform_probe_page{{namespace="{PROBE}"}})', 2)):
        got = until(lambda q=query, w=want: (lambda n: n if n == w else None)(number(q)), 120)
        say(got == want, f"metrics: {what} of {want}", number(query) if got != want else "")
    say(number("ceph_osd_up") >= 0 and len(metrics("ceph_health_status")) == 1, "metrics: Ceph's health", metrics("ceph_health_status"))
    full = number("100 * ceph_cluster_total_used_raw_bytes / ceph_cluster_total_bytes")
    say(0 < full < 85, "metrics: Ceph's fill level", f"{full:.1f} %")
    down = until(lambda: (lambda d: d if not d else None)(metrics("up == 0")) is not None and "none", 60)
    say(down == "none", "metrics: every target answers", [m for m, _ in metrics("up == 0")] if down != "none" else "")
    # 20 s apart: 15 in 5 minutes, 30 if both copies counted.
    most = number('max(count_over_time(up{job="kubelet"}[5m]))')
    say(most <= 16, "metrics: a value counts once", f"{most:.0f} in 5 minutes")


def check_logs(line):
    got = until(lambda: logs(f'{{namespace="{PROBE}", pod="writer"}} |= "{line}"'), 120)
    say(len(got or []) == 1, "logs: a line of a Pod, once", len(got or []))
    nodes = {n["metadata"]["name"] for n in get("nodes")["items"]}
    missing = until(lambda: "none" if nodes <= log_nodes() else None, 60)
    say(missing == "none", f"logs: of all {len(nodes)} nodes", nodes - log_nodes() or "")
    events = until(lambda: logs(f'{{job="kubernetes-events", namespace="{PROBE}"}}'), 120) or []
    lines = [text for _, _, text in events]
    say(lines and len(lines) == len(set(lines)), "logs: Kubernetes' events, each once", f"{len(lines)}, {len(set(lines))} different")


def log_nodes():
    answer = grafana("/api/datasources/proxy/uid/loki/loki/api/v1/label/node/values")
    return set(answer.get("data") or [])


def check_objects():
    budgets = get("pdb", "-A")["items"]
    name = lambda b: f"{b['metadata']['namespace']}/{b['metadata']['name']}"
    ours = sorted(name(b) for b in budgets if b["metadata"]["namespace"] in PLATFORM)
    say(ours == BUDGETS, "budgets: the four of the platform", ours)
    others = sorted({b["metadata"]["namespace"] for b in budgets} - set(PLATFORM))
    say(set(others) <= {"rook-ceph", PROBE, "calico-system"}, "budgets: no unexpected ones", others)
    blocked = [name(b) for b in budgets if b["status"]["disruptionsAllowed"] < 1 and b["metadata"]["namespace"] != PROBE]
    say(not blocked, "budgets: each lets one Pod go", blocked)
    pods = [p for p in get("pods", "-A")["items"] if p["metadata"]["namespace"] in PLATFORM]
    for label, namespace, want in (("traefik", "traefik-external", 2), ("traefik", "traefik-internal", 2), ("grafana", "grafana", 2), ("vmstorage", "victoria-metrics", 3)):
        at = [p["spec"].get("nodeName") for p in pods if p["metadata"]["namespace"] == namespace and p["metadata"].get("labels", {}).get("app.kubernetes.io/name") == label]
        say(len(at) == want == len(set(at)), f"{namespace}: {want} of {label} on {want} nodes", at if len(at) != want or len(set(at)) != want else "")
    unhealthy = [p["metadata"]["name"] for p in pods if p["status"]["phase"] not in ("Running", "Succeeded")]
    say(not unhealthy, "every Pod of the platform runs", unhealthy)
    killed = [f"{p['metadata']['name']}/{c['name']}" for p in pods for c in p["status"].get("containerStatuses", [])
              for s in (c.get("lastState", {}), c.get("state", {})) if s.get("terminated", {}).get("reason") == "OOMKilled"]
    say(not killed, "none was killed for its memory", killed)
    without = [f"{p['metadata']['namespace']}/{p['metadata']['name']}/{c['name']}" for p in pods for c in p["spec"]["containers"]
               if not c.get("resources", {}).get("limits", {}).get("memory") or not c["resources"].get("requests", {}).get("memory")]
    say(not without, "every container has a request and a limit of memory", without)
    claims = [c for c in get("pvc", "-A")["items"] if c["metadata"]["namespace"] in PLATFORM]
    say(len(claims) == 7 and all(c["spec"]["storageClassName"] == "ceph-block" and c["status"]["phase"] == "Bound" for c in claims), "seven volumes on ceph-block", len(claims))


def bao_as(namespace, account, role, *arguments):
    """`bao` with the rights of a ServiceAccount: the exit code and what it said."""
    token = kubectl("-n", namespace, "create", "token", account, "--audience", "openbao")
    script = 'read -r jwt; BAO_TOKEN=$(printf %s "$jwt" | bao write -field=token "auth/kubernetes/login" role="$0" jwt=-) || exit 9; export BAO_TOKEN; exec bao "$@"'
    done = subprocess.run(["kubectl", "--kubeconfig", str(KUBECONFIG), "-n", "openbao", "exec", "-i", "openbao-0", "-c", "openbao", "--", "sh", "-c", script, role, *arguments],
                          input=token, capture_output=True, text=True, timeout=60)
    return done.returncode, done.stdout + done.stderr


def check_openbao():
    said = json.loads(kubectl("-n", "openbao", "exec", "openbao-0", "-c", "openbao", "--", "bao", "status", "-format=json", check=False))
    say(said["initialized"] and not said["sealed"], "OpenBao is unsealed", said["version"])
    objects = get("externalsecrets", "-A")["items"]
    late = [o["metadata"]["name"] for o in objects if not any(c["type"] == "Ready" and c["status"] == "True" for c in o.get("status", {}).get("conditions", []))]
    say(len(objects) >= 4 and not late, f"{len(objects)} ExternalSecrets are ready", late or "")
    code, said = bao_as("argocd", "app-secrets", "app-argocd", "kv", "get", "-mount=kv", "-field=created", "argocd/admin-password")
    say(code == 0, "OpenBao: a namespace reads its own secret", said if code else "")
    for what, call in (("a namespace does not read another one's", ("argocd", "app-secrets", "app-argocd", "kv", "get", "-mount=kv", "-field=created", "grafana/admin-password")),
                       ("a namespace does not write its own", ("argocd", "app-secrets", "app-argocd", "kv", "put", "-mount=kv", "argocd/admin-password", "value=x")),
                       ("another account has no login", ("argocd", "default", "app-argocd", "token", "lookup")),
                       ("another namespace has no login", (PROBE, "default", "app-argocd", "token", "lookup")),
                       ("another account is no administrator", ("argocd", "app-secrets", "openbao-admin", "token", "lookup"))):
        code, said = bao_as(*call)
        refused = code != 0 and ("permission denied" in said or "not authorized" in said)
        say(refused, f"OpenBao: {what}", "" if refused else said.strip()[-200:])


def check_ca():
    say(kubectl("-n", PROBE, "wait", "certificate/inside", "--for=condition=Ready", "--timeout=60s", check=False) != "", "CA: a certificate for a name inside the cluster")
    for name, good in (("inside", True), ("foreign", False)):
        secret = json.loads(kubectl("-n", PROBE, "get", "secret", name, "-o", "json", "--ignore-not-found") or "{}")
        crt = base64.b64decode(secret.get("data", {}).get("tls.crt", "")).decode()
        if not crt:
            say(not good, f"CA: {name}", "not issued")
            continue
        done = subprocess.run(["openssl", "verify", "-CAfile", str(CA)], input=crt, capture_output=True, text=True)
        say((done.returncode == 0) == good, f"CA: {name} {'verifies' if good else 'is refused by clients'}", (done.stdout + done.stderr).strip().replace("\n", " ")[-160:])


# ---- Argo CD: an application from a public chart, a shell in its Pod ------------------------

APPLICATION = {
    "apiVersion": "argoproj.io/v1alpha1", "kind": "Application",
    "metadata": {"name": "platform-probe-app", "namespace": "argocd", "finalizers": ["resources-finalizer.argocd.argoproj.io"]},
    "spec": {"project": "infra", "destination": {"server": "https://kubernetes.default.svc", "namespace": "platform-probe-app"},
             "source": {"repoURL": "https://stefanprodan.github.io/podinfo", "chart": "podinfo", "targetRevision": "6.x", "helm": {"valuesObject": {"replicaCount": 1}}},
             "syncPolicy": {"automated": {}, "syncOptions": ["CreateNamespace=true"]}},
}


def shell(token, namespace, pod, container, command, expect):
    """Argo CD's web terminal: a WebSocket that carries JSON; True when `expect` comes back."""
    query = urllib.parse.urlencode({"pod": pod, "container": container, "appName": APPLICATION["metadata"]["name"], "appNamespace": "argocd", "projectName": "infra", "namespace": namespace})
    with TLS.wrap_socket(socket.create_connection((HOST, PORT), 20), server_hostname=ARGOCD) as wire:
        wire.sendall((f"GET /terminal?{query} HTTP/1.1\r\nHost: {ARGOCD}:{PORT}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nOrigin: https://{ARGOCD}:{PORT}\r\n"
                      f"Sec-WebSocket-Key: {base64.b64encode(os.urandom(16)).decode()}\r\nSec-WebSocket-Version: 13\r\nCookie: argocd.token={token}\r\n\r\n").encode())
        got = wire.recv(4096)
        if b" 101 " not in got.split(b"\r\n")[0]:
            return got.split(b"\r\n")[0].decode()

        def send(message):
            data, mask = json.dumps(message).encode(), os.urandom(4)
            head = bytes([0x81, 0x80 | len(data)]) if len(data) < 126 else bytes([0x81, 0xFE]) + struct.pack(">H", len(data))
            wire.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

        time.sleep(2)
        send({"operation": "resize", "cols": 80, "rows": 24})
        wire.settimeout(3)
        # Argo CD tries one shell after another; what is typed while it is at one the Pod does not have is lost. So type again.
        for _ in range(8):
            send({"operation": "stdin", "data": command + "\n"})
            try:
                while more := wire.recv(65536):
                    got += more
                    if expect.encode() in got:
                        return True
            except TimeoutError:
                continue
            break
        return got[-300:].decode(errors="replace")


def check_argocd():
    name, namespace = APPLICATION["metadata"]["name"], APPLICATION["spec"]["destination"]["namespace"]
    kubectl("apply", "-f", "-", stdin=json.dumps(APPLICATION))
    try:
        def healthy():
            status = get("-n", "argocd", "application", name).get("status", {})
            return status.get("health", {}).get("status") == "Healthy" and status.get("sync", {}).get("status") == "Synced"
        say(bool(until(healthy, 240)), "Argo CD deploys an application from a public chart")
        token = json.loads(ask(ARGOCD, "/api/v1/session", {"username": "admin", "password": secret("argocd", "admin-password")})[1])["token"]
        pod = get("-n", namespace, "pods")["items"][0]
        said = shell(token, namespace, pod["metadata"]["name"], pod["spec"]["containers"][0]["name"], "echo $((6*7))-terminal", "42-terminal")
        say(said is True, "Argo CD's web terminal opens a shell", "" if said is True else said)
    finally:
        kubectl("-n", "argocd", "delete", "application", name, "--timeout=180s")
    left = get("-n", namespace, "deployments")["items"]
    say(not left, "Argo CD removes it", len(left))
    kubectl("delete", "namespace", namespace, "--wait=false")


def check():
    line, closed = probe()
    jobs = [(check_access,), (check_openbao,), (check_public,), (check_closed, closed), (check_metrics,), (check_logs, line), (check_objects,), (check_ca,), (check_argocd,)]
    with concurrent.futures.ThreadPoolExecutor(len(jobs)) as pool:
        for job, done in [(j, pool.submit(*j)) for j in jobs]:
            try:
                done.result()
            except Exception as error:  # one broken check must not hide the others
                say(False, job[0].__name__, repr(error)[:500])
    clear()


# ---- failures ---------------------------------------------------------------------------------


def ready(namespace, *selector):
    kubectl("-n", namespace, "wait", "pod", *selector, "--for=condition=Ready", "--timeout=300s")


def fingerprints():
    return {(namespace, name): hashlib.sha256(run(EXAMPLE / "openbao.sh", CLUSTER, "show", namespace, name).encode()).hexdigest()
            for namespace, name in (("argocd", "admin-password"), ("grafana", "secret-key"))}


def openbao_away():
    before, since, answers = fingerprints(), time.time(), []
    kubectl("-n", "openbao", "delete", "pod", "openbao-0", "--wait=false")

    def back():
        answers.append(ask(GRAFANA, "/api/user", headers=basic())[0] == 200 and ask(ARGOCD, "/api/version")[0] == 200)
        pod = get("-n", "openbao", "pod", "openbao-0", "--ignore-not-found") if time.time() - since > 10 else {}
        return any(c["type"] == "Ready" and c["status"] == "True" for c in pod.get("status", {}).get("conditions", [])) and not pod["metadata"].get("deletionTimestamp")
    say(bool(until(back, 300, 1)), "OpenBao taken away: it unseals itself", f"after {time.time() - since:.0f} s")
    say(all(answers), "Grafana and Argo CD answer all the while", f"{len(answers)} times")
    say(until(fingerprints, 60) == before, "what OpenBao held is there")


def failures():
    openbao_away()
    uid = "platform-probe"
    grafana("/api/dashboards/db", {"dashboard": {"uid": uid, "title": "Platform probe", "panels": []}, "overwrite": True})
    since = time.time()
    kubectl("-n", "grafana", "delete", "pod", "-l", "cnpg.io/cluster=grafana-db")
    kept = until(lambda: grafana(f"/api/dashboards/uid/{uid}")["dashboard"]["title"], 300, 3)
    say(kept == "Platform probe", "the database's Pod taken away: the dashboard is there", f"after {time.time() - since:.0f} s")
    ask(GRAFANA, f"/api/dashboards/uid/{uid}", headers=basic(), method="DELETE")

    before = {(s, line) for _, s, line in logs('{namespace="argocd"}', 60)}
    since = time.time()
    kubectl("-n", "loki", "delete", "pod", "loki-0")
    ready("loki", "loki-0")
    lost = until(lambda: (before - {(s, line) for _, s, line in logs('{namespace="argocd"}', 75, 5000)}, "read"), 120)
    say(bool(before) and lost and not lost[0], "Loki taken away: what was read before is there", f"{len(before)} lines, after {time.time() - since:.0f} s")
    objects = json.loads(kubectl("-n", "rook-ceph", "exec", "deploy/rook-ceph-tools", "--", "radosgw-admin", "--rgw-realm=ceph-objectstore", "bucket", "stats", "--bucket=loki"))["usage"].get("rgw.main", {})
    say(objects.get("num_objects", 0) > 0, "Loki's data is in the bucket", f"{objects.get('num_objects', 0)} objects")

    # Two copies: with one storage away an answer is complete, and a second one may not go.
    evict = lambda pod: subprocess.run(["kubectl", "--kubeconfig", str(KUBECONFIG), "create", "--raw", f"/api/v1/namespaces/victoria-metrics/pods/{pod}/eviction", "-f", "-"],
                                       input=json.dumps({"apiVersion": "policy/v1", "kind": "Eviction", "metadata": {"name": pod, "namespace": "victoria-metrics"}}), capture_output=True, text=True)
    query = 'count(count_over_time(up{job="kubelet"}[2m] offset 3m))'
    want = number(query)
    uid = lambda: get("-n", "victoria-metrics", "pod", "vmstorage-metrics-0")["metadata"]["uid"]
    first = uid()
    say(evict("vmstorage-metrics-0").returncode == 0, "a vmstorage is evicted")
    second = evict("vmstorage-metrics-1")
    say("disruption budget" in second.stderr, "a second one is not", second.stderr.strip()[-120:])
    say(number(query) == want, "with one away the answer is the same", want)
    # The one that goes is ready until its end.
    until(lambda: uid() != first, 120, 1)
    ready("victoria-metrics", "vmstorage-metrics-0")


# ---- watch -------------------------------------------------------------------------------------


def watch(seconds):
    probe()
    vip = public_address()
    page = ("sudo ip netns exec k8slab-offlink sh -c 'while :; do echo $(date +%s) $(curl -sk -o /dev/null -m 3 -w %{http_code} "
            f"--resolve page.example.test:443:[{vip}] https://page.example.test/); sleep 1; done'")
    ask_loki = "/api/datasources/proxy/uid/loki/loki/api/v1/query?" + urllib.parse.urlencode({"query": 'sum(count_over_time({namespace="argocd"}[1m]))'})
    ask_metrics = "/api/datasources/proxy/uid/victoriametrics/api/v1/query?query=up"
    asked = {
        "Traefik internal": lambda: ask(f"nothing.{DOMAIN}", timeout=3)[0] == 404,
        "Grafana": lambda: ask(GRAFANA, "/api/user", headers=basic(), timeout=3)[0] == 200,
        "Argo CD": lambda: ask(ARGOCD, "/healthz", timeout=3)[0] == 200,
        "metrics through Grafana": lambda: ask(GRAFANA, ask_metrics, headers=basic(), timeout=3)[0] == 200,
        "logs through Grafana": lambda: ask(GRAFANA, ask_loki, headers=basic(), timeout=3)[0] == 200,
    }
    stop, answers = threading.Event(), {name: [] for name in [*asked, "Traefik external"]}
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    signal.signal(signal.SIGTERM, lambda *_: stop.set())

    def each(name, question):
        while not stop.is_set():
            began = time.time()
            answers[name].append((began, bool(question())))
            stop.wait(max(0, 1 - (time.time() - began)))

    far = subprocess.Popen(["ssh", "-F", str(ROOT / "tests/vagrant/debian13/.vagrant/ssh-config"), "host", page], stdout=subprocess.PIPE, text=True, start_new_session=True)

    def public():
        for line in far.stdout:
            stamp, _, code = line.partition(" ")
            answers["Traefik external"].append((float(stamp), code.strip() == "200"))

    threads = [threading.Thread(target=each, args=item, daemon=True) for item in asked.items()] + [threading.Thread(target=public, daemon=True)]
    for thread in threads:
        thread.start()
    stop.wait(seconds)
    stop.set()
    far.terminate()
    on_host("sudo pkill -f page.example.test || true", check=False)
    time.sleep(4)
    for name, seen in answers.items():
        gaps, began = [], None
        for stamp, good in seen:
            if not good and began is None:
                began = stamp
            if good and began is not None:
                gaps.append((began, stamp - began))
                began = None
        if began is not None:
            gaps.append((began, seen[-1][0] - began))
        lost = sum(not good for _, good in seen)
        clock = lambda s: datetime.datetime.fromtimestamp(s).strftime("%H:%M:%S")
        print(f"{name}: {len(seen)} asked, {lost} without an answer; " + (", ".join(f"{clock(at)} for {long:.0f} s" for at, long in gaps) or "no gap"), flush=True)
    clear()


if __name__ == "__main__":
    mode = sys.argv[1] if len(sys.argv) > 1 else "check"
    if mode == "watch":
        watch(float(sys.argv[2]) if len(sys.argv) > 2 else 60)
    elif mode in ("check", "failures"):
        {"check": check, "failures": failures}[mode]()
        print(f"== {len(failed)} failed" + "".join(f"\n   {f}" for f in failed))
        sys.exit(bool(failed))
    else:
        sys.exit(__doc__)

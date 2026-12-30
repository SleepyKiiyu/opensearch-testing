"""OpenSearch access-control tests - Argo CD PostSync Job (after every sync, once the cluster and
every operator resource - users, roles, role bindings, ISM, templates, snapshot policy - are applied).

Test case 1: LDAP group opensearch-admins   (alice) = full administration
Test case 2: LDAP group opensearch-readonly (bob)   = read EVERY index, nothing else
Plus: users without group (carol), wrong password, service accounts, Dashboards, snapshots.
Exit code != 0 when a check fails (the Argo CD sync is then marked as failed).
Standard library only (no pip install).
"""
import base64
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

OS = os.environ["OPENSEARCH_URL"]
OSD = os.environ["DASHBOARDS_URL"]
CTX = ssl.create_default_context(cafile=os.environ.get("CA_FILE", "/etc/sandbox-ca/ca.crt"))
CTX.minimum_version = ssl.TLSVersion.TLSv1_3
RUN = str(int(time.time()))


def secret(name):
    return open(f"/secrets/{name}").read().strip()


USERS = {
    "admin": ("admin", secret("admin/password")),
    "alice": ("alice", secret("ldap/alice")),
    "bob": ("bob", secret("ldap/bob")),
    "carol": ("carol", secret("ldap/carol")),
    "app-writer": ("app-writer", secret("app-writer/password")),
    "monitoring": ("monitoring", secret("monitoring/password")),
    "intruder": ("bob", "not-the-password"),
}
results = []


def call(user, method, url, body=None, headers=None, base=OS):
    u, p = USERS[user]
    h = {"Authorization": "Basic " + base64.b64encode(f"{u}:{p}".encode()).decode()}
    data = None
    if body is not None:
        data = (body if isinstance(body, str) else json.dumps(body)).encode()
        h["Content-Type"] = "application/x-ndjson" if isinstance(body, str) else "application/json"
    h.update(headers or {})
    req = urllib.request.Request(base + url, data=data, method=method, headers=h)
    for attempt in range(5):  # transient connection errors (pod restart, rolling upgrade) are retried
        try:
            with urllib.request.urlopen(req, context=CTX, timeout=30) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if raw[:1] in (b"{", b"[") else raw.decode(errors="replace"))
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                return e.code, json.loads(raw)
            except Exception:
                return e.code, raw.decode(errors="replace")
        except (urllib.error.URLError, ConnectionError, TimeoutError) as e:
            print(f"      retry {attempt + 1}/5 {method} {url}: {e}", flush=True)
            time.sleep(5 * (attempt + 1))
    return 0, "connection failed after 5 attempts"


def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail and not ok else ""), flush=True)


def expect(name, user, method, url, codes, body=None, **kw):
    code, resp = call(user, method, url, body, **kw)
    check(name, code in codes, f"HTTP {code}: {str(resp)[:160]}")
    return code, resp


def roles(user):
    _, d = call(user, "GET", "/_plugins/_security/authinfo")
    return set(d.get("roles", [])) if isinstance(d, dict) else set()


def main():
    # The Job can start while the operator is still rolling a restart (yellow while replicas
    # recover): wait up to 15 minutes for GREEN before testing.
    for _ in range(90):
        code, d = call("admin", "GET", "/_cluster/health?wait_for_status=green&timeout=10s")
        if code == 200 and d.get("status") == "green":
            break
        time.sleep(5)
    check("cluster health is green", code == 200 and d.get("status") == "green", str(d)[:120])

    # The app-logs data stream has no operator resource: the log producer's first write creates
    # it (index template app-logs + role logs-writer). Wait up to 10 minutes for it.
    for _ in range(60):
        code, d = call("admin", "GET", "/_data_stream/app-logs")
        if code == 200:
            break
        time.sleep(10)
    check("data stream app-logs created by the log producer", code == 200, str(d)[:160])

    adm_idx, ro_idx = f"tests-admin-{RUN}", f"tests-readable-{RUN}"
    print("\n# Test case 1 - LDAP opensearch-admins (alice): full administration")
    check("alice is mapped to all_access", "all_access" in roles("alice"), str(roles("alice")))
    expect("alice creates an index", "alice", "PUT", f"/{adm_idx}", {200})
    expect("alice indexes a document", "alice", "POST", f"/{adm_idx}/_doc?refresh=true", {201}, {"msg": "hello"})
    expect("alice reads cluster settings", "alice", "GET", "/_cluster/settings", {200})
    expect("alice reads the security configuration", "alice", "GET", "/_plugins/_security/api/roles", {200})
    expect("alice deletes the index", "alice", "DELETE", f"/{adm_idx}", {200})

    print("\n# Test case 2 - LDAP opensearch-readonly (bob): read every index, nothing else")
    r = roles("bob")
    check("bob is mapped to readonly-all + kibana_user + dashboards-read-only",
          {"readonly-all", "kibana_user", "dashboards-read-only"} <= r, str(r))
    expect("admin creates a fresh index for bob to read", "admin", "PUT", f"/{ro_idx}", {200})
    expect("admin indexes into it", "admin", "POST", f"/{ro_idx}/_doc?refresh=true", {201}, {"msg": "readable"})
    code, d = expect("bob searches the fresh index (any index is readable)", "bob", "GET", f"/{ro_idx}/_search", {200})
    expect("bob searches the app-logs data stream", "bob", "GET", "/app-logs/_search?size=1", {200})
    expect("bob searches every index (_all)", "bob", "GET", "/_search?size=0", {200})
    expect("bob lists indices (_cat/indices)", "bob", "GET", "/_cat/indices?format=json", {200})
    expect("bob cannot index a document", "bob", "POST", f"/{ro_idx}/_doc", {403}, {"msg": "nope"})
    expect("bob cannot create an index", "bob", "PUT", f"/tests-bob-{RUN}", {403})
    expect("bob cannot delete an index", "bob", "DELETE", f"/{ro_idx}", {403})
    expect("bob cannot change cluster settings", "bob", "PUT", "/_cluster/settings", {403},
           {"transient": {"cluster.routing.allocation.enable": "all"}})
    expect("bob cannot read the security configuration", "bob", "GET", "/_plugins/_security/api/roles", {403})
    expect("admin deletes the readable index", "admin", "DELETE", f"/{ro_idx}", {200})

    print("\n# Other identities")
    expect("carol (LDAP user, no group) authenticates", "carol", "GET", "/_plugins/_security/authinfo", {200})
    expect("carol cannot search", "carol", "GET", "/app-logs/_search", {403})
    expect("wrong password is rejected", "intruder", "GET", "/", {401})
    expect("app-writer writes to the app-logs data stream", "app-writer", "POST", "/app-logs/_doc", {201},
           {"@timestamp": "2026-01-01T00:00:00Z", "level": "INFO", "service": "tests", "message": "test",
            "environment": "test", "host": "tests", "trace_id": RUN, "http": {"status": 200, "latency_ms": 1.0}})
    expect("app-writer cannot read other indices", "app-writer", "GET", "/security-auditlog-*/_search", {403})
    expect("app-writer cannot delete the data stream", "app-writer", "DELETE", "/_data_stream/app-logs", {403})
    expect("monitoring reads Prometheus metrics", "monitoring", "GET", "/_prometheus/metrics", {200})
    code, d = call("admin", "POST", "/app-logs/_count", {"query": {"bool": {
        "filter": [{"range": {"@timestamp": {"gte": "now-5m"}}}], "must_not": [{"term": {"service": "tests"}}]}}})
    check("log-producer documents arrived in the last 5 minutes", code == 200 and d.get("count", 0) > 0, str(d)[:120])

    print("\n# Security configuration files (securityconfig Secret, applied by securityadmin)")
    code, d = call("admin", "GET", "/_plugins/_security/api/audit")
    cfg = d.get("config", {}) if isinstance(d, dict) else {}
    check("audit logging enabled from audit.yml", code == 200 and cfg.get("enabled") is True
          and "monitoring" in cfg.get("audit", {}).get("ignore_users", []), str(d)[:160])

    print("\n# Lifecycle / snapshots")
    expect("ISM policy app-logs exists", "admin", "GET", "/_plugins/_ism/policies/app-logs", {200})
    expect("snapshot repository verifies", "admin", "POST", "/_snapshot/snapshots/_verify", {200})
    expect("snapshot policy exists", "admin", "GET", "/_plugins/_sm/policies/scheduled-snapshots", {200})

    print("\n# OpenSearch Dashboards (LDAP login + read-only mode)")
    xsrf = {"osd-xsrf": "true"}
    expect("bob logs into Dashboards", "bob", "POST", "/auth/login", {200},
           {"username": "bob", "password": USERS["bob"][1]}, headers=xsrf, base=OSD)
    expect("alice logs into Dashboards", "alice", "POST", "/auth/login", {200},
           {"username": "alice", "password": USERS["alice"][1]}, headers=xsrf, base=OSD)
    ip = {"attributes": {"title": f"tests-{RUN}*", "timeFieldName": "@timestamp"}}
    code, d = expect("alice creates a saved object (index pattern)", "alice", "POST",
                     f"/api/saved_objects/index-pattern/tests-{RUN}", {200}, ip,
                     headers={**xsrf, "securitytenant": "global"}, base=OSD)
    expect("bob cannot create saved objects (read-only mode)", "bob", "POST",
           f"/api/saved_objects/index-pattern/tests-bob-{RUN}", {403}, ip,
           headers={**xsrf, "securitytenant": "global"}, base=OSD)
    if code == 200:
        call("alice", "DELETE", f"/api/saved_objects/index-pattern/tests-{RUN}",
             headers={**xsrf, "securitytenant": "global"}, base=OSD)

    failed = [n for n, ok, _ in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} checks passed")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()

#!/usr/bin/env bash
# End-to-end checks of the lab. Exit code = number of failed checks.
set -uo pipefail
source "$(dirname "$0")/lib.sh"

FAIL=0
ok()   { printf '  \e[32mPASS\e[0m %s\n' "$1"; }
ko()   { printf '  \e[31mFAIL\e[0m %s\n' "$1"; FAIL=$((FAIL+1)); }
check() { local name="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$name"; else ko "$name"; fi; }

secret() { "${K[@]}" -n "$1" get secret "$2" -o "jsonpath={.data.$3}" | base64 -d; }

CA=$(ca_file)
ADMIN_PW=$(secret "$NS" "$NAME-admin-credentials" password)
DASH_PW=$(secret "$NS" "$NAME-dashboards-credentials" password)
ALICE_PW=$(secret ldap openldap-bootstrap alice)
BOB_PW=$(secret ldap openldap-bootstrap bob)
APP_PW=$(vault kv get -field=password "secret/$VPATH/app-writer")

echo "Environment: $LAB_ENV ($NAME in namespace $NS)"
pf "$NS" "svc/$NAME" 9200:9200
pf "$NS" "svc/$NAME-dashboards" 5601:5601
OS=https://localhost:9200
# code <user:pass> <method> <path> [body] -> HTTP status code
code() { curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" -u "$1" -X "$2" "$OS$3" \
           -H 'Content-Type: application/json' ${4:+-d "$4"}; }
jget() { curl -s --cacert "$CA" -u "$1" "$OS$2"; }

echo "== TLS (cert-manager)"
check "HTTP cert verifies against lab CA"     curl -sf --cacert "$CA" -o /dev/null -u "admin:$ADMIN_PW" "$OS"
check "HTTP cert issued by 'Lab Root CA'"     bash -c "openssl s_client -connect localhost:9200 -servername localhost </dev/null 2>/dev/null | openssl x509 -noout -issuer | grep -q 'Lab Root CA'"
check "Dashboards served over TLS (lab CA)"   curl -sf --cacert "$CA" -o /dev/null https://localhost:5601/api/status -u "admin:$ADMIN_PW"

echo "== Cluster + Vault-managed internal users"
check "cluster health is green"               bash -c "curl -s --cacert '$CA' -u 'admin:$ADMIN_PW' '$OS/_cluster/health' | grep -q '\"status\":\"green\"'"
check "3 nodes joined"                        bash -c "curl -s --cacert '$CA' -u 'admin:$ADMIN_PW' '$OS/_cat/nodes' | wc -l | grep -qx 3"
check "admin/admin demo password rejected"    test "$(code admin:admin GET /)" = 401
check "kibanaserver auth (Vault password)"    test "$(code "kibanaserver:$DASH_PW" GET /_plugins/_security/authinfo)" = 200

echo "== LDAP authentication / authorization"
check "alice (LDAP) authenticates"            test "$(code "alice:$ALICE_PW" GET /_plugins/_security/authinfo)" = 200
check "alice has backend role os-admins"      bash -c "curl -s --cacert '$CA' -u 'alice:$ALICE_PW' '$OS/_plugins/_security/authinfo' | grep -q os-admins"
check "alice is mapped to all_access"         bash -c "curl -s --cacert '$CA' -u 'alice:$ALICE_PW' '$OS/_plugins/_security/authinfo' | grep -q all_access"
check "bob is mapped to logs_reader"          bash -c "curl -s --cacert '$CA' -u 'bob:$BOB_PW' '$OS/_plugins/_security/authinfo' | grep -q logs_reader"
check "wrong LDAP password rejected"          test "$(code "bob:wrong" GET /)" = 401

echo "== Terraform-managed security objects"
check "app-writer can index into app-logs-*"  test "$(code "app-writer:$APP_PW" POST /app-logs-default/_doc?refresh=true '{"@timestamp":"2026-12-20T12:00:00Z","level":"info","service":"smoke","message":"hello"}')" = 201
check "bob can search app-logs-*"             test "$(code "bob:$BOB_PW" GET /app-logs-default/_search)" = 200
check "bob cannot write app-logs-*"           test "$(code "bob:$BOB_PW" POST /app-logs-default/_doc '{"message":"nope"}')" = 403
check "bob cannot read cluster settings"      test "$(code "bob:$BOB_PW" GET /_cluster/settings)" = 403
check "alice can manage indices"              test "$(code "alice:$ALICE_PW" PUT /smoke-alice-tmp)" = 200
code "alice:$ALICE_PW" DELETE /smoke-alice-tmp >/dev/null
check "ISM policy attached to app-logs-default" bash -c "curl -s --cacert '$CA' -u 'admin:$ADMIN_PW' '$OS/_plugins/_ism/explain/app-logs-default' | grep -q app-logs-retention"
check "index template applied (level=keyword)"  bash -c "curl -s --cacert '$CA' -u 'admin:$ADMIN_PW' '$OS/app-logs-default/_mapping' | grep -q '\"level\":{\"type\":\"keyword\"}'"

echo "== Dashboards LDAP login"
check "bob logs into Dashboards"              test "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" -X POST https://localhost:5601/auth/login -H 'osd-xsrf: true' -H 'Content-Type: application/json' -d "{\"username\":\"bob\",\"password\":\"$BOB_PW\"}")" = 200

echo "== Terraform drift"
pf_cleanup; PF_PIDS=()
check "terraform plan shows no changes"       bash -c "'$ROOT/scripts/tf.sh' plan -detailed-exitcode -input=false"

echo; [ "$FAIL" -eq 0 ] && echo "ALL CHECKS PASSED" || echo "$FAIL CHECK(S) FAILED"
exit "$FAIL"

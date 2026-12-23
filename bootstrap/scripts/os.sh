#!/usr/bin/env bash
# Operations helpers for one OpenSearch environment (no REST ingress: port-forward + admin
# credentials read from the cluster's Secret, never printed).
#   os.sh api     <env>              port-forward https://localhost:9200 (prints the curl recipe)
#   os.sh curl    <env> <args...>    curl the REST API as admin, TLS verified
#   os.sh health  <env>              cluster health + nodes + shards summary
#   os.sh restore-drill <env>        snapshot -> delete -> restore -> verify document count
source "$(dirname "$0")/lib.sh"
CMD=${1:?usage: os.sh <api|curl|health|restore-drill> <env> [args]}; ENVN=${2:?environment (test|prod)}; shift 2
NS="opensearch-$ENVN"; NAME="$ENVN-opensearch"; HOST="$NAME.$NS.svc"; PORT=19200
k -n cert-manager get cm sandbox-ca -o jsonpath='{.data.ca\.crt}' > "$WORK/ca.crt"
AUTH="$WORK/$NAME.netrc"
( umask 077; printf 'machine %s login admin password %s\n' "$HOST" \
    "$(k -n "$NS" get secret "$NAME-admin-credentials" -o jsonpath='{.data.password}' | base64 -d)" > "$AUTH" )
# CT overrides the content type (bulk = application/x-ndjson)
oscurl() { curl -s --netrc-file "$AUTH" --cacert "$WORK/ca.crt" --resolve "$HOST:$PORT:127.0.0.1" \
             -H "Content-Type: ${CT:-application/json}" "$@"; }
URL="https://$HOST:$PORT"

case "$CMD" in
  api)
    log "https://$HOST:9200 forwarded to localhost:9200 (Ctrl-C to stop). Example:"
    echo "  curl --cacert $WORK/ca.crt --resolve $HOST:9200:127.0.0.1 -u admin https://$HOST:9200/_cluster/health?pretty"
    k -n "$NS" port-forward "svc/$NAME" 9200:9200 ;;
  curl)
    pf "$NS" "svc/$NAME" "$PORT:9200"
    path=$1; shift; oscurl "$URL$path" "$@"; echo ;;
  health)
    pf "$NS" "svc/$NAME" "$PORT:9200"
    oscurl "$URL/_cluster/health?pretty"
    oscurl "$URL/_cat/nodes?v&h=name,node.role,cluster_manager,heap.percent,ram.percent,cpu,load_1m,disk.used_percent"
    oscurl "$URL/_cat/shards?v&h=index,shard,prirep,state,node&s=state" | grep -v STARTED || echo "all shards STARTED" ;;
  restore-drill)
    pf "$NS" "svc/$NAME" "$PORT:9200"
    idx="restore-drill-$(date +%s)"; snap="drill-$(date +%s)"
    log "1. index $idx with 100 documents"
    oscurl -X PUT "$URL/$idx" -d '{"settings":{"number_of_shards":1,"number_of_replicas":1}}' >/dev/null
    for i in $(seq 1 100); do printf '{"index":{}}\n{"n":%d}\n' "$i"; done > "$WORK/drill.ndjson"
    CT=application/x-ndjson oscurl -X POST "$URL/$idx/_bulk?refresh=true" --data-binary @"$WORK/drill.ndjson" >/dev/null
    before=$(oscurl "$URL/$idx/_count" | python3 -c 'import json,sys;print(json.load(sys.stdin)["count"])')
    log "2. snapshot $snap (repository 'snapshots' = SeaweedFS S3)"
    oscurl -X PUT "$URL/_snapshot/snapshots/$snap?wait_for_completion=true" \
      -d "{\"indices\":\"$idx\",\"include_global_state\":false}" | python3 -c 'import json,sys;s=json.load(sys.stdin)["snapshot"];print("   state", s["state"], s["shards"])'
    log "3. delete the index (simulated data loss)"
    oscurl -X DELETE "$URL/$idx" >/dev/null
    log "4. restore"
    oscurl -X POST "$URL/_snapshot/snapshots/$snap/_restore?wait_for_completion=true" -d "{\"indices\":\"$idx\"}" >/dev/null
    after=$(oscurl "$URL/$idx/_count" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("count",-1))')
    log "5. documents before=$before after=$after"
    oscurl -X DELETE "$URL/$idx" >/dev/null; oscurl -X DELETE "$URL/_snapshot/snapshots/$snap" >/dev/null
    [[ "$before" == 100 && "$after" == 100 ]] && log "RESTORE DRILL PASSED" || die "RESTORE DRILL FAILED" ;;
  *) die "unknown command $CMD" ;;
esac

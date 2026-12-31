"""log-producer: writes synthetic application logs into an OpenSearch data stream.

Production habits shown here:
  * TLS verified against the lab CA, hostname checked (no verify_certs=False)
  * credentials from environment variables (Kubernetes Secret <- External Secrets <- Vault)
  * bulk API with op_type=create (the only write allowed on a data stream)
  * exponential backoff on errors, graceful shutdown on SIGTERM
  * Prometheus metrics + liveness endpoint, JSON logs
"""
import json
import logging
import os
import random
import signal
import socket
import threading
import time
import uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from opensearchpy import OpenSearch, helpers
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

URL = os.environ["OPENSEARCH_URL"]
DATA_STREAM = os.environ.get("DATA_STREAM", "app-logs")
BATCH = int(os.environ.get("BATCH_SIZE", "20"))
INTERVAL = float(os.environ.get("INTERVAL_SECONDS", "2"))
ENVIRONMENT = os.environ.get("ENVIRONMENT", "unknown")
POD = socket.gethostname()

EVENTS = Counter("log_producer_events_total", "Documents sent, by result", ["result"])
BULK = Histogram("log_producer_bulk_seconds", "Bulk request duration")
LAST_OK = Gauge("log_producer_last_success_timestamp_seconds", "Unix time of the last successful bulk")
heartbeat = time.time()
stop = threading.Event()


class JsonFormatter(logging.Formatter):
    def format(self, record):
        return json.dumps({"ts": datetime.now(timezone.utc).isoformat(), "level": record.levelname,
                           "msg": record.getMessage(), "pod": POD})


handler = logging.StreamHandler()
handler.setFormatter(JsonFormatter())
logging.basicConfig(level=logging.INFO, handlers=[handler])
logging.getLogger("opensearch").setLevel(logging.WARNING)   # no log line per HTTP request
log = logging.getLogger("producer")

SERVICES = ["checkout", "payments", "search", "auth", "catalog"]
LEVELS = ["INFO"] * 80 + ["WARN"] * 12 + ["ERROR"] * 6 + ["DEBUG"] * 2
MESSAGES = {
    "INFO": ["request served", "user logged in", "cache hit", "order created"],
    "WARN": ["slow downstream call", "retrying request", "cache miss storm"],
    "ERROR": ["upstream timeout", "payment declined by provider", "database connection reset"],
    "DEBUG": ["feature flag evaluated"],
}


def event():
    level = random.choice(LEVELS)
    status = 200 if level in ("INFO", "DEBUG") else random.choice([429, 500, 502, 503, 504])
    return {
        "@timestamp": datetime.now(timezone.utc).isoformat(),
        "level": level,
        "service": random.choice(SERVICES),
        "message": random.choice(MESSAGES[level]),
        "http": {"status": status, "latency_ms": round(random.lognormvariate(3.5, 0.6), 1)},
        "trace_id": uuid.uuid4().hex,
        "environment": ENVIRONMENT,
        "host": POD,
    }


class Health(BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        if self.path == "/metrics":
            body, ctype, code = generate_latest(), CONTENT_TYPE_LATEST, 200
        elif self.path == "/healthz":
            alive = time.time() - heartbeat < 120
            body, ctype, code = (b"ok" if alive else b"stuck"), "text/plain", (200 if alive else 500)
        else:
            body, ctype, code = b"not found", "text/plain", 404
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def main():
    global heartbeat
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    threading.Thread(target=ThreadingHTTPServer(("0.0.0.0", 8000), Health).serve_forever, daemon=True).start()

    client = OpenSearch(
        hosts=[URL],
        http_auth=(os.environ["OPENSEARCH_USERNAME"], os.environ["OPENSEARCH_PASSWORD"]),
        # verify_certs=True checks the chain AND the hostname (urllib3 default); ssl_assert_hostname
        # only takes an explicit hostname string, never True.
        use_ssl=True, verify_certs=True, ssl_show_warn=True,
        ca_certs=os.environ.get("OPENSEARCH_CA", "/etc/sandbox-ca/ca.crt"),
        timeout=15, retry_on_timeout=True, max_retries=2,
    )
    log.info(f"producing to {URL}/{DATA_STREAM} batch={BATCH} interval={INTERVAL}s")
    backoff = 1.0
    while not stop.is_set():
        heartbeat = time.time()
        actions = [{"_op_type": "create", "_index": DATA_STREAM, "_source": event()} for _ in range(BATCH)]
        try:
            with BULK.time():
                ok, errors = helpers.bulk(client, actions, raise_on_error=False, stats_only=False)
            EVENTS.labels("indexed").inc(ok)
            if errors:
                EVENTS.labels("rejected").inc(len(errors))
                log.warning(f"{len(errors)} documents rejected, first: {json.dumps(errors[0])[:300]}")
            else:
                LAST_OK.set_to_current_time()
            backoff = 1.0
            stop.wait(INTERVAL)
        except Exception as exc:  # network, auth (401/403) before the operator created the user, ...
            EVENTS.labels("failed").inc(len(actions))
            log.error(f"bulk failed ({type(exc).__name__}: {str(exc)[:200]}), retrying in {backoff:.0f}s")
            stop.wait(backoff)
            backoff = min(backoff * 2, 60)
    log.info("SIGTERM received, stopping")


if __name__ == "__main__":
    main()

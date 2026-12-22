#!/usr/bin/env python3
"""Generate the lab's Grafana dashboards (JSON) into ../dashboards/.

    python3 hack/gen-dashboards.py      (from charts/platform/monitoring)

Kept as code: panels are reviewed in Git like everything else, and metric names stay in one
place. Metrics: OpenSearch exporter plugin (opensearch_*), log producer (log_producer_*).
"""
import json
import pathlib

OUT = pathlib.Path(__file__).resolve().parent.parent / "dashboards"
DS = {"type": "prometheus", "uid": "prometheus"}


class Board:
    def __init__(self, uid, title, tags, variables):
        self.uid, self.title, self.tags, self.vars = uid, title, tags, variables
        self.panels, self.y, self.pid = [], 0, 1

    def row(self, title):
        self.panels.append({"type": "row", "title": title, "id": self.pid, "collapsed": False,
                            "gridPos": {"h": 1, "w": 24, "x": 0, "y": self.y}})
        self.pid += 1
        self.y += 1
        self.x = 0

    def add(self, title, targets, kind="timeseries", w=8, h=8, unit="short", desc="", thresholds=None,
            mappings=None, stack=False):
        if getattr(self, "x", 0) + w > 24:
            self.x, self.y = 0, self.y + h
        panel = {
            "type": kind, "title": title, "id": self.pid, "datasource": DS, "description": desc,
            "gridPos": {"h": h, "w": w, "x": self.x, "y": self.y},
            "targets": [{"datasource": DS, "expr": e, "legendFormat": l, "refId": chr(65 + i)}
                        for i, (e, l) in enumerate(targets)],
            "fieldConfig": {"defaults": {"unit": unit, "thresholds": {"mode": "absolute", "steps":
                            thresholds or [{"color": "green", "value": None}]}, "mappings": mappings or []},
                            "overrides": []},
            "options": {},
        }
        if kind == "timeseries":
            panel["fieldConfig"]["defaults"]["custom"] = {"lineWidth": 1, "fillOpacity": 10,
                                                          "stacking": {"mode": "normal" if stack else "none"}}
            panel["options"] = {"legend": {"displayMode": "list", "placement": "bottom"},
                                "tooltip": {"mode": "multi"}}
        if kind == "stat":
            panel["options"] = {"colorMode": "background", "graphMode": "none", "reduceOptions":
                                {"calcs": ["lastNotNull"], "fields": "", "values": False}}
        self.panels.append(panel)
        self.pid += 1
        self.x = getattr(self, "x", 0) + w

    def write(self, name):
        dash = {
            "uid": self.uid, "title": self.title, "tags": self.tags, "schemaVersion": 39, "version": 1,
            "editable": False, "refresh": "30s", "time": {"from": "now-3h", "to": "now"},
            "templating": {"list": self.vars}, "panels": self.panels,
        }
        (OUT / f"{name}.json").write_text(json.dumps(dash, indent=1) + "\n")
        print("wrote", OUT / f"{name}.json", len(self.panels), "panels")


def var(name, query, label, multi=False):
    return {"name": name, "label": label, "type": "query", "datasource": DS, "refresh": 2,
            "query": {"query": query, "refId": name}, "definition": query, "multi": multi,
            "includeAll": multi, "current": {}, "sort": 1}


OUT.mkdir(exist_ok=True)
C = 'cluster="$cluster"'
STATUS = [{"type": "value", "options": {"0": {"text": "GREEN", "color": "green"},
                                         "1": {"text": "YELLOW", "color": "yellow"},
                                         "2": {"text": "RED", "color": "red"}}}]

# ------------------------------------------------------------------ OpenSearch cluster
b = Board("opensearch-cluster", "OpenSearch - cluster", ["opensearch", "sandbox"],
          [var("cluster", "label_values(opensearch_cluster_status, cluster)", "Cluster"),
           var("node", f'label_values(opensearch_jvm_mem_heap_used_percent{{{C}}}, node)', "Node", multi=True)])
b.row("Health")
b.add("Status", [(f"max(opensearch_cluster_status{{{C}}})", "")], "stat", w=4, h=4, mappings=STATUS,
      desc="0 green, 1 yellow (replicas missing), 2 red (primaries missing)")
b.add("Nodes", [(f"max(opensearch_cluster_nodes_number{{{C}}})", "")], "stat", w=4, h=4)
b.add("Data nodes", [(f"max(opensearch_cluster_datanodes_number{{{C}}})", "")], "stat", w=4, h=4)
b.add("Active shards", [(f'max(opensearch_cluster_shards_number{{{C},type="active"}})', "")], "stat", w=4, h=4)
b.add("Unassigned shards", [(f'max(opensearch_cluster_shards_number{{{C},type="unassigned"}})', "")], "stat",
      w=4, h=4, thresholds=[{"color": "green", "value": None}, {"color": "orange", "value": 1}])
b.add("Pending cluster tasks", [(f"max(opensearch_cluster_pending_tasks_number{{{C}}})", "")], "stat", w=4, h=4,
      thresholds=[{"color": "green", "value": None}, {"color": "orange", "value": 5}])
b.row("Traffic")
b.add("Indexing rate (docs/s)", [(f'sum by (node) (rate(opensearch_indices_indexing_index_count{{{C},node=~"$node"}}[5m]))', "{{node}}")], w=8)
b.add("Search rate (queries/s)", [(f'sum by (node) (rate(opensearch_indices_search_query_count{{{C},node=~"$node"}}[5m]))', "{{node}}")], w=8)
b.add("Search latency (avg per query)", [(
    f'sum by (node) (rate(opensearch_indices_search_query_time_seconds{{{C},node=~"$node"}}[5m])) / '
    f'sum by (node) (rate(opensearch_indices_search_query_count{{{C},node=~"$node"}}[5m]))', "{{node}}")], w=8, unit="s")
b.add("Indexing latency (avg per doc)", [(
    f'sum by (node) (rate(opensearch_indices_indexing_index_time_seconds{{{C},node=~"$node"}}[5m])) / '
    f'sum by (node) (rate(opensearch_indices_indexing_index_count{{{C},node=~"$node"}}[5m]))', "{{node}}")], w=8, unit="s")
b.add("Thread pool rejections (write/search)", [(
    f'sum by (node, name) (increase(opensearch_threadpool_threads_count{{{C},node=~"$node",type="rejected",name=~"write|search"}}[5m]))',
    "{{node}} {{name}}")], w=8)
b.add("Documents / store size", [(f"max(opensearch_indices_doc_number{{{C}}})", "docs (node max)"),
                                 (f"sum(opensearch_indices_store_size_bytes{{{C}}})", "store bytes")], w=8)
b.row("JVM and resources")
b.add("Heap used %", [(f'max by (node) (opensearch_jvm_mem_heap_used_percent{{{C},node=~"$node"}})', "{{node}}")],
      w=8, unit="percent", thresholds=[{"color": "green", "value": None}, {"color": "red", "value": 85}])
b.add("GC time (s/s)", [(f'sum by (node, gc) (rate(opensearch_jvm_gc_collection_time_seconds{{{C},node=~"$node"}}[5m]))', "{{node}} {{gc}}")], w=8, unit="s")
b.add("Circuit breakers tripped", [(f'sum by (node, name) (increase(opensearch_circuitbreaker_tripped_count{{{C},node=~"$node"}}[15m]))', "{{node}} {{name}}")], w=8)
b.add("CPU %", [(f'max by (node) (opensearch_process_cpu_percent{{{C},node=~"$node"}})', "{{node}}")], w=8, unit="percent")
b.add("Disk used % (watermarks 85/90/95)", [(
    f'max by (node) (1 - opensearch_fs_path_available_bytes{{{C},node=~"$node"}} / opensearch_fs_path_total_bytes{{{C},node=~"$node"}})', "{{node}}")],
      w=8, unit="percentunit", thresholds=[{"color": "green", "value": None}, {"color": "orange", "value": 0.85}, {"color": "red", "value": 0.9}])
b.add("Open file descriptors", [(f'max by (node) (opensearch_process_file_descriptors_open_number{{{C},node=~"$node"}})', "{{node}}")], w=8)
b.write("opensearch-cluster")

# ------------------------------------------------------------------ log producer
p = Board("log-producer", "Log producer", ["opensearch", "sandbox"],
          [var("namespace", "label_values(log_producer_events_total, namespace)", "Namespace")])
p.row("Throughput")
p.add("Events/s by result", [('sum by (result) (rate(log_producer_events_total{namespace="$namespace"}[5m]))', "{{result}}")], w=12, stack=True)
p.add("Bulk duration p95", [('histogram_quantile(0.95, sum by (le) (rate(log_producer_bulk_seconds_bucket{namespace="$namespace"}[5m])))', "p95")], w=6, unit="s")
p.add("Seconds since last success", [('time() - max(log_producer_last_success_timestamp_seconds{namespace="$namespace"})', "")], "stat", w=6, unit="s",
      thresholds=[{"color": "green", "value": None}, {"color": "red", "value": 300}])
p.write("log-producer")

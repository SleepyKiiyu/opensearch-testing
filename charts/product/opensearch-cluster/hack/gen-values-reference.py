#!/usr/bin/env python3
"""Generate values.reference.yaml: EVERY field of the OpenSearchCluster CRD, commented,
with its type and description, laid out exactly like the `cluster:` block of values.yaml.

The chart passes each `cluster.*` section to the CRD unchanged, so any field listed here can be
copied (uncommented) into values.yaml or envs/<env>/values.yaml.

    uv run --with pyyaml hack/gen-values-reference.py   (from charts/product/opensearch-cluster)

Source: the CRD shipped with the vendored operator chart (../opensearch-operator/files).
"""
import pathlib
import textwrap

import yaml

HERE = pathlib.Path(__file__).resolve().parent.parent
CRD = HERE.parent / "opensearch-operator/files/opensearch.org_opensearchclusters.yaml"
OUT = HERE / "values.reference.yaml"

# Plain Kubernetes types: shown as one line pointing to the Kubernetes API reference.
K8S = {
    "affinity": "Affinity", "tolerations": "[]Toleration", "nodeSelector": "map[string]string",
    "resources": "ResourceRequirements", "securityContext": "SecurityContext",
    "podSecurityContext": "PodSecurityContext", "env": "[]EnvVar", "imagePullSecrets": "[]LocalObjectReference",
    "topologySpreadConstraints": "[]TopologySpreadConstraint", "hostAliases": "[]HostAlias",
    "initContainers": "[]Container", "sidecarContainers": "[]Container", "volumeClaimTemplate": "PersistentVolumeClaimSpec",
    "persistentVolumeClaim": "PersistentVolumeClaimSpec", "emptyDir": "EmptyDirVolumeSource",
    "hostPath": "HostPathVolumeSource", "csi": "CSIVolumeSource", "projected": "ProjectedVolumeSource",
    "secret": "SecretVolumeSource", "configMap": "ConfigMapVolumeSource", "labelSelector": "LabelSelector",
}
WIDTH = 100


def first_sentences(text, limit=220):
    text = " ".join((text or "").split())
    return text if len(text) <= limit else text[:limit].rsplit(" ", 1)[0] + " ..."


def kind(p):
    t = p.get("type", "object")
    if t == "array":
        return "[]" + kind(p.get("items", {}))
    if "enum" in p:
        return f"{t} (one of: {', '.join(map(str, p['enum']))})"
    if p.get("x-kubernetes-int-or-string"):
        return "int|string"
    if t == "object" and "additionalProperties" in p and "properties" not in p:
        return "map[string]" + kind(p["additionalProperties"]) if isinstance(p["additionalProperties"], dict) else "map"
    return t


def emit(lines, name, p, depth, required=False, in_list=False):
    pad = "  " * depth
    desc = first_sentences(p.get("description", ""))
    meta = kind(p) + (", required" if required else "") + (f", default {p['default']!r}" if "default" in p else "")
    for chunk in textwrap.wrap(f"{desc} [{meta}]" if desc else f"[{meta}]", WIDTH - len(pad) - 4):
        lines.append(f"# {pad}# {chunk}")
    prefix = "- " if in_list else ""
    if name in K8S:
        lines.append(f"# {pad}{prefix}{name}: {{}}   # Kubernetes {K8S[name]}: https://kubernetes.io/docs/reference/kubernetes-api/")
        return
    props = p.get("properties")
    if p.get("type") == "array" and p.get("items", {}).get("properties"):
        lines.append(f"# {pad}{prefix}{name}:")
        item = p["items"]
        req = set(item.get("required", []))
        for i, (k, v) in enumerate(item["properties"].items()):
            sub = []
            emit(sub, k, v, depth + 2, k in req)
            if i == 0:  # the first field of the list item carries the "- "
                for j, l in enumerate(sub):
                    if not l[2:].lstrip().startswith("#"):
                        sub[j] = "# " + "  " * (depth + 1) + "- " + l[2:].lstrip()
                        break
            lines.extend(sub)
        return
    if props:
        lines.append(f"# {pad}{prefix}{name}:")
        req = set(p.get("required", []))
        for k, v in props.items():
            emit(lines, k, v, depth + 1, k in req)
        return
    example = {"string": '""', "integer": "0", "boolean": "false", "number": "0"}.get(p.get("type"), "")
    if p.get("type") == "array":
        example = "[]"
    elif p.get("type") == "object" or "additionalProperties" in p:
        example = "{}"
    if "default" in p:
        example = yaml.safe_dump(p["default"], default_flow_style=True).strip().removesuffix("...").strip()
    lines.append(f"# {pad}{prefix}{name}: {example}")


def main():
    crd = yaml.safe_load(CRD.read_text())
    version = crd["spec"]["versions"][0]
    spec = version["schema"]["openAPIV3Schema"]["properties"]["spec"]
    lines = [
        "# =================================================================================================",
        "# OpenSearchCluster - COMPLETE option reference (generated, do not edit)",
        f"# CRD: {crd['metadata']['name']} {version['name']} from the vendored operator chart "
        f"({(HERE.parent / 'opensearch-operator/Chart.yaml').read_text().split('version:')[1].split()[0]})",
        "# Regenerate: uv run --with pyyaml hack/gen-values-reference.py",
        "#",
        "# Every section below maps 1:1 to `cluster.<section>` in values.yaml (the chart passes it through).",
        "# Uncomment what you need in values.yaml or envs/<env>/values.yaml.",
        "# =================================================================================================",
        "# cluster:",
    ]
    req = set(spec.get("required", []))
    for k, v in spec["properties"].items():
        lines.append("#")
        emit(lines, k, v, 1, k in req)
    OUT.write_text("\n".join(lines) + "\n")
    print(f"wrote {OUT} ({len(lines)} lines)")


if __name__ == "__main__":
    main()

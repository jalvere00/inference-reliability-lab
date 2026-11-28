#!/usr/bin/env nu
# Run loadgen/loadgen.py as a pod in the cluster, wait for it, save its log and print the SLO report.
# In-cluster on purpose: a laptop port-forward dies when the vLLM pod does, which would break every drill.
#
# Usage: nu scripts/loadtest.nu <label> [--concurrency 8] [--duration 1920] [--warmup 120] [--out results/<dir>]
# Example (60 s smoke run): nu scripts/loadtest.nu smoke --concurrency 2 --duration 60 --warmup 0

const NS = "loadtest"
const IMAGE = "python:3.13.3-slim"

def --wrapped main [
    label: string                    # Run name (a-z, 0-9, -); becomes the pod name and the log file name
    --concurrency (-c): int = 8      # Concurrent closed-loop clients
    --duration (-d): int = 1920      # Seconds, including warm-up (default: 2 min warm-up + 30 min run)
    --warmup (-w): int = 120         # Seconds at the start excluded from the SLO numbers
    --out (-o): string = ""          # Directory for the log; default results/<today>-loadtest
    ...rest: string                  # Extra loadgen.py arguments, e.g. --max-tokens 64
] {
    if ($label !~ '^[a-z0-9][a-z0-9-]*$') { error make {msg: "label: lowercase letters, digits and dashes only"} }
    let repo = ($env.FILE_PWD | path join ".." | path expand)
    let out_dir = if $out == "" { $repo | path join "results" $"(date now | format date '%Y-%m-%d')-loadtest" } else { $out | path expand }
    mkdir $out_dir
    let name = $"loadgen-($label)"
    let log = ($out_dir | path join $"($label).jsonl")

    kubectl create namespace $NS --dry-run=client -o yaml | kubectl apply -f - | ignore
    let script = ($repo | path join "loadgen" "loadgen.py")
    kubectl -n $NS create configmap loadgen $"--from-file=($script)" --dry-run=client -o yaml | kubectl apply -f - | ignore
    kubectl -n $NS delete pod $name --ignore-not-found | ignore

    let args = ([
        "--label" $label "--concurrency" ($concurrency | into string)
        "--duration" ($duration | into string) "--warmup" ($warmup | into string)
    ] | append $rest)
    let cmd = $"pip install -q --root-user-action=ignore --disable-pip-version-check httpx==0.28.1 && exec python -u /app/loadgen.py ($args | str join ' ')"

    {
        apiVersion: "v1"
        kind: "Pod"
        metadata: {name: $name, namespace: $NS, labels: {app: "loadgen"}}
        spec: {
            restartPolicy: "Never"
            # No GPU toleration, so it lands on the system node, not next to vLLM.
            containers: [{
                name: "loadgen"
                image: $IMAGE
                command: ["sh" "-c" $cmd]
                resources: {requests: {cpu: "500m", memory: "128Mi"}, limits: {memory: "512Mi"}}
                volumeMounts: [{name: "script", mountPath: "/app"}]
            }]
            volumes: [{name: "script", configMap: {name: "loadgen"}}]
        }
    } | to json | kubectl apply -f - | ignore

    let finish = (date now) + ($"($duration)sec" | into duration)
    print $"Started pod ($NS)/($name): ($concurrency) clients for ($duration) s, ends ~($finish | format date '%H:%M:%S')."
    print $"Follow it: kubectl -n ($NS) logs -f ($name)"

    # Poll until the pod finishes. Allow duration + 5 min (pip install, last in-flight requests).
    let give_up = (date now) + ($"(($duration + 300))sec" | into duration)
    mut phase = ""
    loop {
        $phase = (kubectl -n $NS get pod $name -o "jsonpath={.status.phase}" | complete | get stdout | str trim)
        if $phase in ["Succeeded" "Failed"] or (date now) > $give_up { break }
        sleep 15sec
    }

    kubectl -n $NS logs $name | save --force $log
    print $"Pod phase: ($phase). Log: ($log)"
    python ($repo | path join "loadgen" "analyze.py") $log
}

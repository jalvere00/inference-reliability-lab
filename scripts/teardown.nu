#!/usr/bin/env nu
# Destroy the lab with Terraform, then verify nothing billable is left in the project.
# Usage: nu scripts/teardown.nu [--yes] [--check-only]

const PROJECT = "ai-infra-lab-jalv"

# gcloud list commands for resources that cost money while they exist.
# Disks and forwarding rules catch things Terraform doesn't own (PVC disks, LoadBalancer services).
const CHECKS = [
    [label args];
    ["GKE clusters" [container clusters list]]
    ["VM instances" [compute instances list]]
    ["Disks" [compute disks list]]
    ["Forwarding rules" [compute forwarding-rules list]]
    ["Static IPs" [compute addresses list]]
]

def list-names [gcloud: string, args: list<string>] {
    let r = (^$gcloud ...$args --project $PROJECT --format "value(name)" | complete)
    if $r.exit_code != 0 {
        error make {msg: $"gcloud ($args | str join ' ') failed: ($r.stderr | str trim)"}
    }
    $r.stdout | lines | where {|l| ($l | str trim) != "" }
}

def main [
    --yes (-y)      # Pass -auto-approve to terraform destroy
    --check-only    # Skip destroy, only verify the project is empty
] {
    let gcloud = if (which gcloud.cmd | is-not-empty) { "gcloud.cmd" } else { "gcloud" }
    let tf_dir = ($env.FILE_PWD | path join ".." "terraform" | path expand)

    if not $check_only {
        let approve = if $yes { ["-auto-approve"] } else { [] }
        ^terraform $"-chdir=($tf_dir)" destroy ...$approve
        if $env.LAST_EXIT_CODE != 0 {
            error make {msg: "terraform destroy failed; resources may still be running"}
        }
    }

    print $"Checking project ($PROJECT) for leftover resources..."
    let results = ($CHECKS | each {|c|
        let names = (list-names $gcloud $c.args)
        {resource: $c.label, count: ($names | length), names: ($names | str join ", ")}
    })
    print ($results | table)

    let leftover = ($results | where count > 0)
    if ($leftover | is-empty) {
        print "Clean: no clusters, VMs, disks, forwarding rules or static IPs remain."
    } else {
        print $"(ansi red)LEFTOVER RESOURCES — still billing. Delete them in the console or with gcloud.(ansi reset)"
        exit 1
    }
}

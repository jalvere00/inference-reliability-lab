# Idle guard: a forgotten session must not run the GPU node overnight (it happened on 2026-11-23,
# ~10 h idle). Cloud Scheduler calls the GKE API once, gpu_max_hours after the cluster is created,
# to resize the GPU pool to 0. The system pool stays (cents per hour); `terraform destroy` still
# removes everything, including this job.
#
# The deadline is fixed at creation (ignore_changes), so later applies don't push it back.
# To extend a session: terraform apply -replace=google_cloud_scheduler_job.gpu_idle_guard

resource "google_project_service" "cloudscheduler" {
  service = "cloudscheduler.googleapis.com"

  # Keep the API enabled across teardowns; re-enabling it every session adds a minute to apply.
  disable_on_destroy = false
}

resource "google_service_account" "gpu_idle_guard" {
  account_id   = "gpu-idle-guard"
  display_name = "Scales the lab GPU node pool to 0 after gpu_max_hours"
}

# Resizing a node pool needs container.clusters.update.
resource "google_project_iam_member" "gpu_idle_guard" {
  project = var.project_id
  role    = "roles/container.clusterAdmin"
  member  = "serviceAccount:${google_service_account.gpu_idle_guard.email}"
}

locals {
  gpu_deadline = timeadd(plantimestamp(), "${var.gpu_max_hours}h")
}

resource "google_cloud_scheduler_job" "gpu_idle_guard" {
  name        = "${var.cluster_name}-gpu-idle-guard"
  region      = var.region
  description = "Resize ${google_container_node_pool.gpu.name} to 0 at ${local.gpu_deadline}"

  # Fires once: this minute, hour, day and month (UTC). Teardown deletes the job long before it would repeat.
  schedule  = formatdate("m h D M *", local.gpu_deadline)
  time_zone = "Etc/UTC"

  retry_config {
    retry_count = 3
  }

  http_target {
    http_method = "POST"
    uri         = "https://container.googleapis.com/v1/projects/${var.project_id}/locations/${var.zone}/clusters/${google_container_cluster.lab.name}/nodePools/${google_container_node_pool.gpu.name}:setSize"
    body        = base64encode(jsonencode({ nodeCount = 0 }))
    headers = {
      "Content-Type" = "application/json"
    }

    oauth_token {
      service_account_email = google_service_account.gpu_idle_guard.email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }

  lifecycle {
    ignore_changes = [schedule, description]
  }

  depends_on = [
    google_project_service.cloudscheduler,
    google_project_iam_member.gpu_idle_guard,
  ]
}

resource "google_container_cluster" "lab" {
  name     = var.cluster_name
  location = var.zone

  # Manage node pools separately
  initial_node_count = 0

  deletion_protection = false

  release_channel {
    channel = "REGULAR"
  }
}

resource "google_container_node_pool" "system" {
  name       = "system"
  cluster    = google_container_cluster.lab.name
  location   = var.zone
  node_count = 1

  node_config {
    machine_type = "e2-standard-2"
    spot         = true
    disk_size_gb = 50
  }
}

resource "google_container_node_pool" "gpu" {
  name       = "gpu-l4-spot"
  cluster    = google_container_cluster.lab.name
  location   = var.zone
  node_count = 1

  node_config {
    machine_type = "g2-standard-4"
    spot         = true
    disk_size_gb = 100

    guest_accelerator {
      type  = "nvidia-l4"
      count = 1
      gpu_driver_installation_config {
        gpu_driver_version = "DEFAULT"
      }
    }

    taint {
      key    = "nvidia.com/gpu"
      value  = "present"
      effect = "NO_SCHEDULE"
    }
  }
}
variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "zone" {
  type    = string
  default = "us-central1-a"
}

variable "cluster_name" {
  type    = string
  default = "inference-lab"
}

variable "gpu_max_hours" {
  description = "Hours after cluster creation when the idle guard scales the GPU pool to 0."
  type        = number
  default     = 4
}

variable "alert_email" {
  description = "Address that receives SLO alert emails. Set it in terraform.tfvars (gitignored)."
  type        = string
}

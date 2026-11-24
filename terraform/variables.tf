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

variable "alert_email" {
  description = "Address that receives SLO alert emails. Set it in terraform.tfvars (gitignored)."
  type        = string
}

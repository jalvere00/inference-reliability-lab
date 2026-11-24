# SLO burn-rate alerts for the vLLM endpoint (docs/slo.md), evaluated by Cloud Monitoring on
# Managed Prometheus data. The SLO window is one 30-minute reference run, so the windows are
# short: a fast burn spends the run's whole error budget in ~3 minutes, a slow burn in ~15.

locals {
  ns   = "namespace=\"inference\""
  chat = "namespace=\"inference\",handler=\"/v1/chat/completions\""

  # Fraction of bad events over a window; WINDOW is replaced with each burn window below.
  # Managed Prometheus normalizes bucket labels: vLLM's le="2.0" is stored as le="2".
  slis = {
    availability = {
      title  = "availability"
      budget = 0.01
      bad    = "sum(rate(http_requests_total{${local.chat},status=\"5xx\"}[WINDOW])) / sum(rate(http_requests_total{${local.chat}}[WINDOW]))"
    }
    ttft = {
      title  = "TTFT p95 <= 2 s"
      budget = 0.05
      bad    = "1 - sum(rate(vllm:time_to_first_token_seconds_bucket{${local.ns},le=\"2\"}[WINDOW])) / sum(rate(vllm:time_to_first_token_seconds_count{${local.ns}}[WINDOW]))"
    }
    tpot = {
      title  = "TPOT p95 <= 100 ms"
      budget = 0.05
      bad    = "1 - sum(rate(vllm:request_time_per_output_token_seconds_bucket{${local.ns},le=\"0.1\"}[WINDOW])) / sum(rate(vllm:request_time_per_output_token_seconds_count{${local.ns}}[WINDOW]))"
    }
    e2e = {
      title  = "E2E p95 <= 15 s"
      budget = 0.05
      bad    = "1 - sum(rate(vllm:e2e_request_latency_seconds_bucket{${local.ns},le=\"15\"}[WINDOW])) / sum(rate(vllm:e2e_request_latency_seconds_count{${local.ns}}[WINDOW]))"
    }
  }

  # Multi-window burn rates: the long window proves the burn is real, the short one that it is
  # still happening (so the alert clears soon after recovery).
  burns = {
    fast = { long = "5m", short = "1m", rate = 10, severity = "CRITICAL" }
    slow = { long = "15m", short = "5m", rate = 2, severity = "WARNING" }
  }

  burn_alerts = {
    for pair in setproduct(keys(local.slis), keys(local.burns)) :
    "${pair[0]}-${pair[1]}" => {
      sli   = pair[0]
      speed = pair[1]
      query = format("(%s > %.4g) and (%s > %.4g)",
        replace(local.slis[pair[0]].bad, "WINDOW", local.burns[pair[1]].long),
        local.slis[pair[0]].budget * local.burns[pair[1]].rate,
        replace(local.slis[pair[0]].bad, "WINDOW", local.burns[pair[1]].short),
        local.slis[pair[0]].budget * local.burns[pair[1]].rate,
      )
    }
  }
}

resource "google_monitoring_notification_channel" "email" {
  display_name = "${var.cluster_name} alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

resource "google_monitoring_alert_policy" "burn" {
  for_each = local.burn_alerts

  display_name = "${var.cluster_name}: ${local.slis[each.value.sli].title} ${each.value.speed} burn"
  combiner     = "OR"
  severity     = local.burns[each.value.speed].severity

  conditions {
    display_name = "${local.slis[each.value.sli].title} burning ${local.burns[each.value.speed].rate}x budget"
    condition_prometheus_query_language {
      query               = each.value.query
      evaluation_interval = "30s"
      labels = {
        severity = each.value.speed == "fast" ? "page" : "ticket"
      }
      # The vLLM metrics only exist once the endpoint has served traffic.
      disable_metric_validation = true
    }
  }

  documentation {
    subject   = "[${each.value.speed} burn] ${local.slis[each.value.sli].title}"
    mime_type = "text/markdown"
    content   = <<-EOT
      The **${local.slis[each.value.sli].title}** SLO is failing at ${local.burns[each.value.speed].rate}x the rate its error budget allows
      (${format("%.4g", local.slis[each.value.sli].budget * 100)}% of requests per 30-minute run), over both the last ${local.burns[each.value.speed].long} and ${local.burns[each.value.speed].short}.

      Runbook: `docs/runbooks/${each.value.sli}-burn.md`. Dashboards: Grafana "SLO report" and "vLLM serving".
    EOT
  }

  alert_strategy {
    auto_close = "1800s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}

# Not an SLO alert: catches a crash-looping or hung server even when no load is running.
# 10 minutes leaves room for a normal cold start (~4.5 min) without paging on every deploy.
resource "google_monitoring_alert_policy" "vllm_down" {
  display_name = "${var.cluster_name}: vLLM metrics endpoint down"
  combiner     = "OR"
  severity     = "WARNING"

  conditions {
    display_name = "vLLM scrape target down for 10 minutes"
    condition_prometheus_query_language {
      # == 0: the pod exists but /metrics doesn't answer. absent(): no target at all, e.g. the pod is
      # Pending because the GPU node was preempted or scaled to 0 by the idle guard.
      query                     = "up{${local.ns},job=\"vllm\"} == 0 or absent(up{${local.ns},job=\"vllm\"})"
      duration                  = "600s"
      evaluation_interval       = "30s"
      disable_metric_validation = true
    }
  }

  documentation {
    subject   = "vLLM metrics endpoint down"
    mime_type = "text/markdown"
    content   = "Managed Prometheus has failed to scrape vLLM, or had no vLLM pod to scrape, for 10 minutes. Runbook: `docs/runbooks/vllm-down.md`."
  }

  alert_strategy {
    auto_close = "1800s"
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
}

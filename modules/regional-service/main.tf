// The service account gets the three built-in observability roles
// individually, unless the caller passes observability_role: a single
// combined role (see the observability-role module) that costs one project
// IAM policy member entry instead of three, to keep projects with many
// services under the policy's 1,500-member limit.
resource "google_project_iam_member" "metrics-writer" {
  count = var.enable_observability_iam && var.observability_role == null ? 1 : 0

  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${var.service_account}"
}

resource "google_project_iam_member" "trace-writer" {
  count = var.enable_observability_iam && var.observability_role == null ? 1 : 0

  project = var.project_id
  role    = "roles/cloudtrace.agent"
  member  = "serviceAccount:${var.service_account}"
}

resource "google_project_iam_member" "profiler-writer" {
  count = var.enable_observability_iam && var.observability_role == null ? 1 : 0

  project = var.project_id
  role    = "roles/cloudprofiler.agent"
  member  = "serviceAccount:${var.service_account}"
}

resource "google_project_iam_member" "observability" {
  count = var.enable_observability_iam && var.observability_role != null ? 1 : 0

  project = var.project_id
  role    = var.observability_role
  member  = "serviceAccount:${var.service_account}"
}

// State-address migration for deployments created when the three grants
// above had no count, so they see a rename rather than destroy/create.
moved {
  from = google_project_iam_member.metrics-writer
  to   = google_project_iam_member.metrics-writer[0]
}

moved {
  from = google_project_iam_member.trace-writer
  to   = google_project_iam_member.trace-writer[0]
}

moved {
  from = google_project_iam_member.profiler-writer
  to   = google_project_iam_member.profiler-writer[0]
}

locals {
  // Pull out the containers from var.containers that has no port
  sidecars = {
    for key, value in var.containers : key => value if length(value.ports) == 0
  }
  // Pull out the main container from var.containers that has a port.
  // There should be only one of them, but using a map to make it easier to
  // iterate over and look up the ko_builds.
  has_port = {
    for key, value in var.containers : key => value if length(value.ports) > 0
  }

  // Cloud Run defaults missing per-container CPU limits to 1 vCPU. Instances
  // below 1 total vCPU are valid only on Gen1 with concurrency set to 1.
  effective_cpu_limits = concat(
    [for v in values(var.containers) : coalesce(try(v.resources.limits.cpu, null), "1000m")],
    var.enable_otel_sidecar ? [coalesce(try(var.otel_resources.limits.cpu, null), "1000m")] : [],
  )
  effective_millicpu = [
    for cpu in local.effective_cpu_limits : (
      endswith(cpu, "m") ? tonumber(trimsuffix(cpu, "m")) : tonumber(cpu) * 1000
    )
  ]
  total_effective_millicpu                   = sum(concat([0], local.effective_millicpu))
  effective_max_instance_request_concurrency = coalesce(var.scaling.max_instance_request_concurrency, 80)

  // scaling with var.regional-scaling applied, per region. coalesce errors when
  // every argument is null, hence the try for service_max_instances, which has
  // no default.
  scaling = {
    for r in keys(var.regions) : r => {
      min_instances         = coalesce(try(var.regional-scaling[r].min_instances, null), var.scaling.min_instances)
      max_instances         = coalesce(try(var.regional-scaling[r].max_instances, null), var.scaling.max_instances)
      service_max_instances = try(coalesce(try(var.regional-scaling[r].service_max_instances, null), var.scaling.service_max_instances), null)
    }
  }

  extra_metrics_ports = toset(flatten([
    for c in values(var.containers) : [
      for e in c.env : e.value
      if e.name == "METRICS_PORT"
    ]
  ]))
  metrics_targets = join(", ", [
    for t in distinct(concat(["localhost:2112"], [for p in local.extra_metrics_ports : "localhost:${p}"])) : "\"${t}\""
  ])

  // The native histogram scrape keys need opentelemetry-collector-contrib
  // v0.142.0 or later, and older collectors reject unknown keys at startup,
  // so when scraping is disabled the keys are omitted from the rendered
  // config entirely rather than set to false.
  // https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/main/receiver/prometheusreceiver/README.md#prometheus-native-histograms
  native_histograms_config = var.scrape_native_histograms ? join("\n", [
    "        # Negotiate the Prometheus protobuf format with targets that",
    "        # serve native histograms, which the text format cannot carry.",
    "        scrape_native_histograms: true",
    "        # Keep emitting classic _bucket series alongside native histograms",
    "        # so existing dashboards and recording rules keep working.",
    "        always_scrape_classic_histograms: true",
    "",
  ]) : ""

  // With no keep list, render the rules the template used to inline, so
  // services that do not opt in keep the same OTEL_CONFIG and see no
  // revision roll. process_start_time_seconds is kept past scrape relabeling
  // for the metricstarttime processor; filter/process_start_time drops it
  // before export.
  go_metrics_default = [
    "          # Drop process_* except process_start_time_seconds, which the",
    "          # metricstarttime processor below reads and then drops itself.",
    "          # Relabel regexes are RE2 (no lookahead), so mark the one to keep",
    "          # with a scratch label, drop the unmarked rest, then drop the label.",
    "          # The scratch label uses the reserved __tmp prefix so it can never",
    "          # collide with a label an application exports.",
    "          - source_labels: [ __name__ ]",
    "            regex: 'process_start_time_seconds'",
    "            target_label: __tmp_keep_process_start_time",
    "            replacement: 'true'",
    "          - source_labels: [ __name__, __tmp_keep_process_start_time ]",
    "            regex: 'process_.*;'",
    "            action: drop",
    "          - regex: __tmp_keep_process_start_time",
    "            action: labeldrop",
    "          - source_labels: [ __name__ ]",
    "            regex: '^go_.*'",
    "            action: drop",
  ]
  // RE2 has no negative lookahead, so "all go_*/process_* but these" needs a
  // scratch label. process_start_time_seconds rides along for the same reason
  // as above.
  go_metrics_keep_listed = [
    "          - source_labels: [ __name__ ]",
    "            regex: '^(${join("|", concat(["process_start_time_seconds"], var.keep_go_metrics))})$'",
    "            target_label: __tmp_keep_go",
    "            replacement: keep",
    "          - source_labels: [ __name__, __tmp_keep_go ]",
    "            regex: '^(go|process)_.*;$'",
    "            action: drop",
    "          - regex: '^__tmp_keep_go$'",
    "            action: labeldrop",
  ]
  go_metrics_config = join("\n", concat(length(var.keep_go_metrics) == 0 ? local.go_metrics_default : local.go_metrics_keep_listed, [""]))

  default_labels = {
    basename(abspath(path.module)) = var.name
    terraform-module               = basename(abspath(path.module))
  }

  squad_label = {
    "squad" : var.team
    "team" : var.team
  }

  product_label = var.product != "" ? {
    product = var.product
  } : {}

  main_container_idx = keys(local.has_port)[0]
  main_container     = local.has_port[local.main_container_idx]
}

check "exactly_one_main_container" {
  assert {
    condition     = length(local.has_port) == 1
    error_message = "Exactly one container with ports must be specified."
  }
}

// Deploy the service into each of our regions.
resource "google_cloud_run_v2_service" "this" {
  for_each = var.regions

  project      = var.project_id
  name         = var.name
  location     = each.key
  labels       = merge(var.labels, local.default_labels, local.squad_label, local.product_label)
  ingress      = var.ingress
  launch_stage = var.launch_stage
  iap_enabled  = local.iap_enabled

  // null (not false) when unset so existing callers see no diff.
  default_uri_disabled = var.default_uri_disabled ? true : null

  depends_on = [google_project_service_identity.iap]

  // null (not []) when unset so existing callers see no diff.
  custom_audiences = length(var.custom_audiences) > 0 ? var.custom_audiences : null

  deletion_protection = var.deletion_protection

  // Service-level scaling bounds instances across all revisions receiving
  // traffic, where template-level scaling only bounds each revision. Cloud
  // Run validates per-instance ephemeral disk reservations (e.g. disk-backed
  // emptyDir volumes) against the regional quota using this combined cap, so
  // services with large volumes must set it to deploy at all.
  dynamic "scaling" {
    for_each = local.scaling[each.key].service_max_instances != null ? [""] : []
    content {
      max_instance_count = local.scaling[each.key].service_max_instances
    }
  }

  // Declaring the split is what reverts an out-of-band revision pin: traffic is
  // Optional+Computed, so an unset block leaves whatever the API already holds.
  dynamic "traffic" {
    for_each = var.manage_traffic ? [""] : []
    content {
      type    = "TRAFFIC_TARGET_ALLOCATION_TYPE_LATEST"
      percent = 100
    }
  }

  template {
    scaling {
      min_instance_count = local.scaling[each.key].min_instances
      max_instance_count = local.scaling[each.key].max_instances
    }
    max_instance_request_concurrency = var.scaling.max_instance_request_concurrency
    execution_environment            = var.execution_environment
    labels                           = merge(var.labels, local.default_labels, local.squad_label, local.product_label)

    vpc_access {
      // A region routed through a Serverless VPC Access connector must not also
      // declare network_interfaces: Cloud Run takes one or the other, and the
      // connector is what replaces direct VPC egress. Regions absent from
      // regional-connector keep direct VPC egress exactly as before.
      dynamic "network_interfaces" {
        for_each = lookup(var.regional-connector, each.key, null) == null ? [""] : []
        content {
          network    = each.value.network
          subnetwork = each.value.subnet
          tags       = var.network_tags
        }
      }
      connector = lookup(var.regional-connector, each.key, null)
      egress    = lookup(var.regional-egress, each.key, var.egress)
    }
    service_account = var.service_account
    timeout         = "${var.request_timeout_seconds}s"

    // A main container has ports. It needs to go first to avoid a bug in the
    // Cloud Run terraform provider where omitting the port{} block does not
    // remove the port from the service.
    containers {
      image   = local.main_container.image
      command = length(local.main_container.command) > 0 ? local.main_container.command : null
      args    = local.main_container.args

      dynamic "ports" {
        for_each = local.main_container.ports
        content {
          name           = ports.value.name
          container_port = ports.value.container_port
        }
      }

      dynamic "resources" {
        for_each = local.main_container.resources != null ? { "" : local.main_container.resources } : {}
        content {
          limits            = resources.value.limits
          cpu_idle          = coalesce(resources.value.cpu_idle, lookup(local.main_container.regional-cpu-idle, each.key, true))
          startup_cpu_boost = resources.value.startup_cpu_boost
        }
      }

      dynamic "env" {
        for_each = local.main_container.env
        content {
          name  = env.value.name
          value = env.value.value
          dynamic "value_source" {
            for_each = env.value.value_source != null ? { "" : env.value.value_source } : {}
            content {
              secret_key_ref {
                secret  = value_source.value.secret_key_ref.secret
                version = value_source.value.secret_key_ref.version
              }
            }
          }
        }
      }

      // Iterate over regional environment variables and look up the
      // appropriate value to pass to each region.
      dynamic "env" {
        for_each = local.main_container.regional-env
        content {
          name  = env.value.name
          value = env.value.value[each.key]
        }
      }

      env {
        name  = "ENABLE_PROFILER"
        value = var.enable_profiler
      }

      env {
        name  = "CHAINGUARD_TEAM"
        value = var.team
      }

      env {
        name  = "CHAINGUARD_PRODUCT"
        value = var.product
      }

      dynamic "volume_mounts" {
        for_each = local.main_container.volume_mounts
        content {
          name       = volume_mounts.value.name
          mount_path = volume_mounts.value.mount_path
        }
      }
      dynamic "startup_probe" {
        for_each = local.main_container.startup_probe != null ? { "" : local.main_container.startup_probe } : {}
        content {
          dynamic "http_get" {
            for_each = startup_probe.value.http_get != null ? { "" : startup_probe.value.http_get } : {}
            content {
              path = http_get.value.path
              port = http_get.value.port
            }
          }
          dynamic "tcp_socket" {
            for_each = startup_probe.value.tcp_socket != null ? { "" : startup_probe.value.tcp_socket } : {}
            content {
              port = tcp_socket.value.port
            }
          }
          dynamic "grpc" {
            for_each = startup_probe.value.grpc != null ? { "" : startup_probe.value.grpc } : {}
            content {
              service = grpc.value.service
              port    = grpc.value.port
            }
          }

          initial_delay_seconds = startup_probe.value.initial_delay_seconds
          period_seconds        = startup_probe.value.period_seconds
          timeout_seconds       = startup_probe.value.timeout_seconds
          failure_threshold     = startup_probe.value.failure_threshold
        }
      }
      dynamic "liveness_probe" {
        for_each = local.main_container.liveness_probe != null ? { "" : local.main_container.liveness_probe } : {}
        content {
          dynamic "http_get" {
            for_each = liveness_probe.value.http_get != null ? { "" : liveness_probe.value.http_get } : {}
            content {
              path = http_get.value.path
              port = http_get.value.port
            }
          }
          dynamic "tcp_socket" {
            for_each = liveness_probe.value.tcp_socket != null ? { "" : liveness_probe.value.tcp_socket } : {}
            content {
              port = tcp_socket.value.port
            }
          }
          dynamic "grpc" {
            for_each = liveness_probe.value.grpc != null ? { "" : liveness_probe.value.grpc } : {}
            content {
              service = grpc.value.service
              port    = grpc.value.port
            }
          }

          initial_delay_seconds = liveness_probe.value.initial_delay_seconds
          period_seconds        = liveness_probe.value.period_seconds
          timeout_seconds       = liveness_probe.value.timeout_seconds
          failure_threshold     = liveness_probe.value.failure_threshold
        }
      }
    }

    // Now the sidecar containers can be added.
    dynamic "containers" {
      for_each = local.sidecars
      content {
        image = containers.value.image
        args  = containers.value.args

        dynamic "resources" {
          for_each = containers.value.resources != null ? { "" : containers.value.resources } : {}
          content {
            limits            = resources.value.limits
            cpu_idle          = coalesce(resources.value.cpu_idle, lookup(containers.value.regional-cpu-idle, each.key, true))
            startup_cpu_boost = resources.value.startup_cpu_boost
          }
        }

        dynamic "env" {
          for_each = containers.value.env
          content {
            name  = env.value.name
            value = env.value.value
            dynamic "value_source" {
              for_each = env.value.value_source != null ? { "" : env.value.value_source } : {}
              content {
                secret_key_ref {
                  secret  = value_source.value.secret_key_ref.secret
                  version = value_source.value.secret_key_ref.version
                }
              }
            }
          }
        }

        // Iterate over regional environment variables and look up the
        // appropriate value to pass to each region.
        dynamic "env" {
          for_each = containers.value.regional-env
          content {
            name  = env.value.name
            value = env.value.value[each.key]
          }
        }

        dynamic "volume_mounts" {
          for_each = containers.value.volume_mounts
          content {
            name       = volume_mounts.value.name
            mount_path = volume_mounts.value.mount_path
          }
        }
      }
    }
    dynamic "containers" {
      for_each = var.enable_otel_sidecar ? [1] : []
      content {
        image = var.otel_collector_image
        // config via env is an option; https://pkg.go.dev/go.opentelemetry.io/collector/service#section-readme
        args = ["--config=env:OTEL_CONFIG"]
        env {
          name = "OTEL_CONFIG"
          value = replace(replace(replace(replace(replace(replace(replace(file("${path.module}/otel-config/config.yaml"),
            "REPLACE_ME_SCRAPE_INTERVAL", var.scrape_interval),
            "REPLACE_ME_TEAM", var.team),
            "REPLACE_ME_PROJECT_ID", var.project_id),
            "REPLACE_ME_NAME", var.name),
            "REPLACE_ME_TARGETS", local.metrics_targets),
            "        # REPLACE_ME_NATIVE_HISTOGRAMS\n", local.native_histograms_config),
          "          # REPLACE_ME_GO_METRICS\n", local.go_metrics_config)
        }

        dynamic "resources" {
          for_each = var.otel_resources != null ? { "" : var.otel_resources } : {}
          content {
            limits            = resources.value.limits
            cpu_idle          = coalesce(resources.value.cpu_idle, true)
            startup_cpu_boost = resources.value.startup_cpu_boost
          }
        }
      }
    }

    dynamic "volumes" {
      for_each = var.volumes
      content {
        name = volumes.value.name

        dynamic "secret" {
          for_each = volumes.value.secret != null ? { "" : volumes.value.secret } : {}
          content {
            secret = secret.value.secret
            dynamic "items" {
              for_each = secret.value.items
              content {
                version = items.value.version
                path    = items.value.path
              }
            }
          }
        }

        dynamic "empty_dir" {
          for_each = volumes.value.empty_dir != null ? { "" : volumes.value.empty_dir } : {}
          content {
            medium     = empty_dir.value.medium
            size_limit = empty_dir.value.size_limit
          }
        }

        dynamic "cloud_sql_instance" {
          for_each = volumes.value.cloud_sql_instance != null ? { "" : volumes.value.cloud_sql_instance } : {}
          content {
            instances = cloud_sql_instance.value.instances
          }
        }
      }
    }

    // Regional volumes
    dynamic "volumes" {
      for_each = var.regional-volumes
      content {
        name = volumes.value.name

        dynamic "gcs" {
          for_each = length(volumes.value.gcs) > 0 ? { "" : volumes.value.gcs[each.key] } : {}
          content {
            bucket        = gcs.value.bucket
            read_only     = gcs.value.read_only
            mount_options = gcs.value.mount_options
          }
        }
        dynamic "nfs" {
          for_each = length(volumes.value.nfs) > 0 ? { "" : volumes.value.nfs[each.key] } : {}
          content {
            server    = nfs.value.server
            path      = nfs.value.path
            read_only = nfs.value.read_only
          }
        }
      }
    }
  }

  lifecycle {
    precondition {
      condition = (
        local.total_effective_millicpu >= 1000
        || (
          var.execution_environment == "EXECUTION_ENVIRONMENT_GEN1"
          && local.effective_max_instance_request_concurrency == 1
        )
      )
      error_message = "Service ${var.name}: total effective CPU across all containers is ${local.total_effective_millicpu}m. Cloud Run requires at least 1000m except on Gen1 with concurrency set to 1."
    }

    ignore_changes = [
      # GCP manages container names automatically
      # Supporting up to 5 total containers (main + sidecars + otel)
      template[0].containers[0].name,
      template[0].containers[1].name,
      template[0].containers[2].name,
      template[0].containers[3].name,
      template[0].containers[4].name,
    ]
  }
}

// Get a project number for this project ID.
data "google_project" "project" {
  count = var.project_number == null ? 1 : 0

  project_id = var.project_id
}

// When the service is behind a load balancer, then it is publicly exposed and responsible
// for handling its own authentication. Callers that want a publicly-reachable service
// gated by Cloud Run IAM (e.g. accessed via `gcloud run services proxy`) can opt out
// by setting `require_authenticated_invocations = true`.
resource "google_cloud_run_v2_service_iam_member" "public-services-are-unauthenticated" {
  for_each = (var.ingress != "INGRESS_TRAFFIC_INTERNAL_ONLY" && !var.require_authenticated_invocations && !local.iap_enabled) ? var.regions : {}

  // Ensure that the service exists before attempting to expose things publicly.
  depends_on = [google_cloud_run_v2_service.this]

  project  = var.project_id
  location = each.key
  name     = google_cloud_run_v2_service.this[each.key].name
  role     = "roles/run.invoker"
  member   = "allUsers"
}

module "slo" {
  count = var.slo.enable ? 1 : 0

  source = "../slo"

  project_id   = var.project_id
  service_name = var.name
  service_type = "CLOUD_RUN"

  regions = keys(var.regions)

  slo = var.slo

  notification_channels = var.notification_channels
}

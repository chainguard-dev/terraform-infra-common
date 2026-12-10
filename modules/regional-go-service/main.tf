terraform {
  required_version = ">= 1.9"

  required_providers {
    ko = {
      source  = "ko-build/ko"
      version = ">= 0.0.21"
    }
    cosign = {
      source  = "chainguard-dev/cosign"
      version = ">= 0.5.5"
    }
    // Required transitively by the regional-service child module; declared
    // here so provider configurations (including test mocks) attach at the
    // root module.
    google      = { source = "hashicorp/google" }
    google-beta = { source = "hashicorp/google-beta" }
  }
}

// Build each of the application images from source.
resource "ko_build" "this" {
  for_each    = var.containers
  base_image  = each.value.source.base_image
  working_dir = each.value.source.working_dir
  importpath  = each.value.source.importpath
  env         = each.value.source.env
}

resource "cosign_sign" "this" {
  for_each = var.containers
  image    = ko_build.this[each.key].image_ref
  conflict = "REPLACE"

  lifecycle {
    precondition {
      # merge() below gives raw_containers precedence, so a key collision
      # would silently replace this signed, source-built image with an
      # unsigned prebuilt one. A collision needs the key in both maps, so
      # checking every source-built name covers all of them.
      condition     = !contains(keys(var.raw_containers), each.key)
      error_message = "raw_containers keys must not collide with containers keys: the raw image would replace the ko-built, cosign-signed container of the same name."
    }
  }
}

module "this" {
  source = "../regional-service"

  project_id = var.project_id
  name       = var.name
  regions    = var.regions
  ingress    = var.ingress
  egress     = var.egress

  default_uri_disabled = var.default_uri_disabled

  manage_traffic = var.manage_traffic

  regional-egress    = var.regional-egress
  regional-connector = var.regional-connector
  network_tags       = var.network_tags

  custom_audiences = var.custom_audiences

  deletion_protection = var.deletion_protection

  resource_manager_tags = var.resource_manager_tags
  project_number        = var.project_number

  service_account = var.service_account
  # Source-built containers get signed images; raw_containers pass through
  # as-is (prebuilt images this module neither builds nor signs).
  containers = merge({
    for name, container in var.containers : name => {
      image             = cosign_sign.this[name].signed_ref
      command           = container.command
      args              = container.args
      ports             = container.ports
      resources         = container.resources
      env               = container.env
      regional-env      = container.regional-env
      regional-cpu-idle = container.regional-cpu-idle
      volume_mounts     = container.volume_mounts
      startup_probe     = container.startup_probe
      liveness_probe    = container.liveness_probe
    }
  }, var.raw_containers)

  labels           = var.labels
  team             = var.team
  product          = var.product
  scaling          = var.scaling
  regional-scaling = var.regional-scaling
  volumes          = var.volumes
  regional-volumes = var.regional-volumes
  enable_profiler  = var.enable_profiler

  enable_observability_iam = var.enable_observability_iam

  enable_otel_sidecar      = var.enable_otel_sidecar
  otel_collector_image     = var.otel_collector_image
  scrape_interval          = var.scrape_interval
  scrape_native_histograms = var.scrape_native_histograms
  keep_go_metrics          = var.keep_go_metrics
  otel_resources           = var.otel_resources
  observability_role       = var.observability_role

  request_timeout_seconds = var.request_timeout_seconds
  execution_environment   = var.execution_environment
  launch_stage            = var.launch_stage

  require_authenticated_invocations = var.require_authenticated_invocations
  iap_members                       = var.iap_members
  iap_enabled                       = var.iap_enabled

  slo = var.slo

  notification_channels = var.notification_channels
}

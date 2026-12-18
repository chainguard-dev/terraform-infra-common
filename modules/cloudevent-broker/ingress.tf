locals {
  ingress_name = coalesce(var.ingress_name, var.name)
}

// Create a dedicated identity as which to run the broker ingress service
// (and authorize it's actions)
resource "google_service_account" "this" {
  project = var.project_id

  # This GSA doesn't need it's own audit rule because it is used in conjunction
  # with regional-go-service, which has a built-in audit rule.

  account_id   = local.ingress_name
  display_name = "Broker Ingress"
  description  = "A dedicated identity for the ${var.name} broker ingress to operate as."
}

// Authorize the ingress identity (and any extra_publishers and
// extra_publisher_groups) to publish events to each of the regional broker
// topics.
// NOTE: we use binding vs. member so this list is authoritative — any
// additional publishers must be declared here via extra_publishers or
// extra_publisher_groups rather than through separate
// google_pubsub_topic_iam_member resources, which would be wiped on every
// apply.
resource "google_pubsub_topic_iam_binding" "ingress-publishes-events" {
  for_each = var.regions

  project = var.project_id
  topic   = google_pubsub_topic.this[each.key].name
  role    = "roles/pubsub.publisher"
  members = concat(
    ["serviceAccount:${google_service_account.this.email}"],
    [for sa in var.extra_publishers : "serviceAccount:${sa}"],
    [for g in var.extra_publisher_groups : "group:${g}"],
  )
}

// Authorize the same service accounts on each dedicated topic, so the ingress
// can route events there. extra_publisher_groups get no grant here, and a type
// with ingress_only leaves extra_publishers off its dedicated topic.
// NOTE: direct extra_publishers and extra_publisher_groups bypass the ingress
// routing entirely; only declare a type in dedicated_topics if no direct
// publisher emits it, or its events will keep landing on the shared topic.
// They also bypass the ingress's ce-actor stamp: a direct publisher sets every
// attribute itself, ce-actor included. On a topic with direct publishers,
// ce-actor is not proof of who sent an event.
resource "google_pubsub_topic_iam_binding" "ingress-publishes-dedicated-events" {
  for_each = local.dedicated-regional-types

  project = var.project_id
  topic   = google_pubsub_topic.dedicated[each.key].name
  role    = "roles/pubsub.publisher"
  members = concat(
    ["serviceAccount:${google_service_account.this.email}"],
    var.dedicated_topics[each.value.type].ingress_only ? [] : [for sa in var.extra_publishers : "serviceAccount:${sa}"],
  )
}

module "this" {
  source             = "../regional-go-service"
  observability_role = var.observability_role
  project_id         = var.project_id
  labels             = var.labels
  name               = local.ingress_name
  regions            = var.regions
  team               = var.team
  product            = var.product

  deletion_protection               = var.deletion_protection
  ingress                           = var.ingress
  require_authenticated_invocations = var.require_authenticated_invocations
  service_account                   = google_service_account.this.email
  containers = {
    "ingress" = {
      source = {
        working_dir = path.module
        importpath  = "./cmd/ingress"
      }
      ports = [{ container_port = 8080 }]
      env = var.trace_sampling_rate == null ? [] : [{
        name  = "OTEL_TRACE_SAMPLING_RATE"
        value = tostring(var.trace_sampling_rate)
      }]
      // Only inject EVENT_TYPE_TOPIC_OVERRIDES when at least one type is routed,
      // so callers not using dedicated_topics see no revision diff.
      regional-env = concat(
        [{
          name  = "PUBSUB_TOPIC"
          value = { for k, v in google_pubsub_topic.this : k => v.name }
        }],
        length(local.routed-types) == 0 ? [] : [{
          name = "EVENT_TYPE_TOPIC_OVERRIDES"
          value = {
            for region in keys(var.regions) : region => join(",", [
              for type in keys(local.routed-types) : "${type}:${google_pubsub_topic.dedicated["${region}-${type}"].name}"
            ])
          }
        }],
      )
      resources = {
        limits = var.limits
      }
      regional-cpu-idle = var.cpu_idle
    }
  }

  scaling = var.scaling

  enable_profiler = var.enable_profiler

  notification_channels = var.notification_channels

  resource_manager_tags = var.resource_manager_tags
}

module "topic" {
  source       = "../dashboard/sections/topic"
  title        = "Broker Events"
  topic_prefix = var.name
}

module "logs" {
  source        = "../dashboard/sections/logs"
  title         = "Service Logs"
  filter        = []
  cloudrun_type = "service"
}

module "http" {
  source       = "../dashboard/sections/http"
  title        = "HTTP"
  filter       = []
  service_name = local.ingress_name
}

module "resources" {
  source        = "../dashboard/sections/resources"
  title         = "Resources"
  filter        = []
  cloudrun_name = local.ingress_name
  cloudrun_type = "service"

  notification_channels = var.notification_channels
}

module "width" { source = "../dashboard/sections/width" }

module "layout" {
  source = "../dashboard/sections/layout"
  sections = [
    module.topic.section,
    module.logs.section,
    module.http.section,
    module.resources.section,
  ]
}

module "dashboard" {
  source = "../dashboard"

  object = {
    displayName = "Cloud Events Broker Ingress: ${var.name}"
    labels = {
      "service" : ""
      "eventing" : ""
    }
    dashboardFilters = [
      {
        # for GCP Cloud Run built-in metrics
        filterType  = "RESOURCE_LABEL"
        stringValue = local.ingress_name
        labelKey    = "service_name"
      },
      {
        # for Prometheus user added metrics
        filterType  = "METRIC_LABEL"
        stringValue = local.ingress_name
        labelKey    = "service_name"
      },
    ]

    // https://cloud.google.com/monitoring/api/ref_v3/rest/v1/projects.dashboards#mosaiclayout
    mosaicLayout = {
      columns = module.width.size
      tiles   = module.layout.tiles,
    }
  }
}

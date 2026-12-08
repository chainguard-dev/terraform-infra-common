terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = ">= 8.7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9.1"
    }
  }
}

resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}

// Limit the length of the service account name with applied random suffix
// so we don't run into name length restrictions for long service names.
module "sa-name" {
  source = "../limited-concat"
  prefix = var.name
  suffix = "-${random_string.suffix.result}"
  // https://cloud.google.com/iam/docs/service-accounts-create
  limit = 30
}

// A dedicated service account for this subscription.
resource "google_service_account" "this" {
  project = var.project_id

  account_id   = module.sa-name.result
  display_name = "Delivery account for ${var.private-service.name} in ${var.private-service.region}."
}

// Lookup the identity of the pubsub service agent.
resource "google_project_service_identity" "pubsub" {
  provider = google-beta
  project  = var.project_id
  service  = "pubsub.googleapis.com"
}

// Authorize Pub/Sub to impersonate the delivery service account to authorize
// deliveries using this service account.
// NOTE: we use binding vs. member because we expect nothing but pubsub to be
// able to assume this identity.
resource "google_service_account_iam_binding" "allow-pubsub-to-mint-tokens" {
  service_account_id = google_service_account.this.name

  role    = "roles/iam.serviceAccountTokenCreator"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

// Authorize this service account to invoke the private service receiving
// events from this trigger.
module "authorize-delivery" {
  source = "../authorize-private-service"

  project_id = var.project_id
  region     = var.private-service.region
  name       = var.private-service.name

  service-account = google_service_account.this.email
}

locals {
  // See https://cloud.google.com/pubsub/docs/subscription-message-filter#filtering_syntax
  filter-elements = concat(
    [for key, value in var.filter : "attributes.ce-${key}=\"${value}\""],
    [for key, value in var.filter_prefix : "hasPrefix(attributes.ce-${key}, \"${value}\")"],
    [for key in var.filter_has_attributes : "attributes:ce-${key}"],
    [for key in var.filter_not_has_attributes : "NOT attributes:ce-${key}"],
    // filter_not is a list (not a map) so the same key can appear multiple
    // times — useful for "skip these N authors" or similar exclusions
    // that share an attribute key.
    [for f in var.filter_not : "NOT attributes.ce-${f.key}=\"${f.value}\""],
  )

  default_labels = {
    basename(abspath(path.module)) = var.name
    terraform-module               = basename(abspath(path.module))
  }
}

resource "google_pubsub_topic" "dead-letter" {
  name = "${var.name}-dlq-${random_string.suffix.result}"

  // The alerting module's per-team DLQ alert matches dead-letter topics on
  // the team label. Keep team until that alert switches to squad.
  labels = merge(
    local.default_labels,
    var.labels,
    { team = var.team },
    var.team == "" ? {} : { squad = var.team },
  )

  message_storage_policy {
    allowed_persistence_regions = [var.private-service.region]
  }
}

// Grant the pubsub service account the ability to send to the dead-letter topic.
resource "google_pubsub_topic_iam_binding" "allow-pubsub-to-send-to-dead-letter" {
  topic = google_pubsub_topic.dead-letter.name

  role    = "roles/pubsub.publisher"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

resource "google_storage_bucket" "dlq_bucket" {
  count    = var.enable_dlq_bucket == false ? 0 : 1
  name     = "${var.name}-dlq-bucket-${random_string.suffix.result}"
  location = var.gcs_region

  uniform_bucket_level_access = true

  labels = merge(local.default_labels, var.labels)
}

// Allow the subscription to publish to the dead letter bucket
resource "google_storage_bucket_iam_binding" "binding_dlq_bucket_reader" {
  count = var.enable_dlq_bucket == false ? 0 : 1

  bucket = google_storage_bucket.dlq_bucket[count.index].name
  role   = "roles/storage.legacyBucketReader"
  members = [
    "serviceAccount:${google_project_service_identity.pubsub.email}"
  ]

  depends_on = [
    google_storage_bucket.dlq_bucket,
  ]
}

resource "google_storage_bucket_iam_binding" "binding_dlq_bucket_creator" {
  count = var.enable_dlq_bucket == false ? 0 : 1

  bucket = google_storage_bucket.dlq_bucket[count.index].name
  role   = "roles/storage.objectCreator"
  members = [
    "serviceAccount:${google_project_service_identity.pubsub.email}"
  ]

  depends_on = [
    google_storage_bucket.dlq_bucket,
  ]
}

// Create a subscription to the dead-letter topic so dead-lettered messages
// are retained. This also allows us to alerts based on better metrics
// like the age or count of dead-lettered messages.
resource "google_pubsub_subscription" "dead-letter-pull-sub" {
  name                       = google_pubsub_topic.dead-letter.name
  topic                      = google_pubsub_topic.dead-letter.name
  message_retention_duration = var.dead_letter_retention
  labels                     = merge(local.default_labels, var.labels)

  // Never expire this subscription. Pub/Sub deletes subscriptions with no
  // subscriber activity after the expiration TTL, and nothing pulls from
  // this subscription in steady state, so any finite TTL means it silently
  // disappears about a day after creation. Messages published to a topic
  // with no subscriptions are dropped, so once that happens dead-lettered
  // events are lost with no retention and no replay path.
  expiration_policy {
    ttl = ""
  }

  enable_message_ordering = true

  dynamic "cloud_storage_config" {
    for_each = var.enable_dlq_bucket == false ? [] : [1]
    content {
      bucket = google_storage_bucket.dlq_bucket[0].name

      max_duration = "300s" # 5 minutes
      max_messages = 1000
    }
  }

  // If GCS bucket is enabled, then we need to ensure that the
  // dead-letter subscription is created after the bucket permissions.
  depends_on = [
    google_storage_bucket_iam_binding.binding_dlq_bucket_reader,
    google_storage_bucket_iam_binding.binding_dlq_bucket_creator,
  ]
}

// Configure the subscription to deliver the events matching our filter to this service
// using the above identity to authorize the delivery..
resource "google_pubsub_subscription" "this" {
  name   = "${var.name}-${random_string.suffix.result}"
  topic  = var.broker
  labels = merge(local.default_labels, var.labels)

  ack_deadline_seconds = var.ack_deadline_seconds

  enable_message_ordering = var.enable_message_ordering

  filter = var.raw_filter == "" ? join(" AND ", local.filter-elements) : var.raw_filter

  push_config {
    push_endpoint = module.authorize-delivery.uri

    // Authenticate requests to this service using tokens minted
    // from the given service account.
    oidc_token {
      service_account_email = google_service_account.this.email
    }

    // Make the body of the push notification the raw Pub/Sub message.
    // Include the Pub/Sub message attributes as HTTP headers.
    // This aligns the shape of the notification with the "binary"
    // Cloud Event delivery form.
    // See: https://cloud.google.com/pubsub/docs/payload-unwrapping
    no_wrapper {
      write_metadata = true
    }
  }

  expiration_policy {
    ttl = "" // This does not expire.
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.dead-letter.id
    max_delivery_attempts = var.max_delivery_attempts
  }

  retry_policy {
    minimum_backoff = "${var.minimum_backoff}s"
    maximum_backoff = "${var.maximum_backoff}s"
  }
}

// Alert when events are dead-lettered from this trigger's subscription.
// A dead-lettered event has exhausted max_delivery_attempts and will never
// be redelivered, so without an alert this is a silent failure mode.
resource "google_monitoring_alert_policy" "dead-letter" {
  count = var.alert_on_dead_letter ? 1 : 0

  // Close after 7 days
  alert_strategy {
    auto_close = "604800s"
  }

  severity = "WARNING"

  combiner = "OR"

  conditions {
    condition_threshold {
      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_DELTA"
      }

      comparison = "COMPARISON_GT"
      duration   = "0s"
      filter     = "resource.type = \"pubsub_subscription\" AND metric.type = \"pubsub.googleapis.com/subscription/dead_letter_message_count\" AND resource.label.\"subscription_id\" = \"${google_pubsub_subscription.this.name}\""

      trigger {
        count = "1"
      }

      threshold_value = 0
    }

    display_name = "Dead-lettered events: ${var.name}"
  }
  display_name = "Dead-lettered events: ${var.name}"

  enabled = "true"

  dynamic "documentation" {
    for_each = var.dead_letter_alert_documentation == "" ? [] : [var.dead_letter_alert_documentation]
    content {
      content   = documentation.value
      mime_type = "text/markdown"
    }
  }

  notification_channels = var.notification_channels
}

// Grant the pubsub service account the ability to Acknowledge messages on this "this" subscription.
resource "google_pubsub_subscription_iam_binding" "allow-pubsub-to-ack" {
  subscription = google_pubsub_subscription.this.name

  role    = "roles/pubsub.subscriber"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

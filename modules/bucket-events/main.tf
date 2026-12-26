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

data "google_storage_bucket" "bucket" { name = var.bucket }

locals {
  lowercase = lower(data.google_storage_bucket.bucket.location)
  region = lookup({
    "us" : "us-central1",
    "eu" : "europe-west1",
    "asia" : "asia-east1",
  }, local.lowercase, local.lowercase)

  default_labels = {
    basename(abspath(path.module)) = var.name
    terraform-module               = basename(abspath(path.module))
  }

  squad_label = {
    squad = var.team
  }

  merged_labels = merge(local.default_labels, local.squad_label, var.labels)
}

resource "random_string" "service-suffix" {
  length  = 4
  upper   = false
  special = false
}

// A dedicated service account for the trampoline service.
resource "google_service_account" "service" {
  project = var.project_id

  account_id   = "${var.name}-${random_string.service-suffix.result}"
  display_name = "Service account for ${var.bucket} trampoline service"
}

resource "random_string" "delivery-suffix" {
  length  = 4
  upper   = false
  special = false
}

// A dedicated service account for this subscription.
resource "google_service_account" "delivery" {
  project = var.project_id

  account_id   = "${var.name}-${random_string.delivery-suffix.result}"
  display_name = "Delivery account for ${var.bucket} events"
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
  service_account_id = google_service_account.delivery.name

  role    = "roles/iam.serviceAccountTokenCreator"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

module "this" {
  source             = "../regional-go-service"
  observability_role = var.observability_role
  project_id         = var.project_id
  name               = var.name
  regions = {
    (local.region) : var.regions[local.region]
  }

  team                = var.team
  product             = var.product
  deletion_protection = var.deletion_protection
  service_account     = google_service_account.service.email
  containers = {
    "trampoline" = {
      source = {
        working_dir = path.module
        importpath  = "./cmd/trampoline"
      }
      ports = [{ container_port = 8080 }]
      env = [{
        name  = "INGRESS_URI"
        value = module.trampoline-emits-events.uri
      }]
    }
  }

  enable_profiler = var.enable_profiler

  notification_channels = var.notification_channels

  resource_manager_tags = var.resource_manager_tags
}

// Authorize the Pub/Sub topic to deliver events to the service.
module "authorize-delivery" {
  source = "../authorize-private-service"

  project_id = var.project_id
  region     = local.region
  // Read off the service, so the grant waits until the service exists.
  name = module.this.names[local.region]

  service-account = google_service_account.delivery.email
}

resource "google_pubsub_topic" "dead-letter" {
  name = "${var.name}-dlq-${random_string.delivery-suffix.result}"
  // The alerting module's per-team DLQ alert matches dead-letter topics on
  // the team label. Keep team until that alert switches to squad.
  labels = merge({ team = var.team }, local.merged_labels)

  message_storage_policy {
    allowed_persistence_regions = [local.region]
  }
}

// Create a subscription to the dead-letter topic so dead-lettered messages
// are retained. This also allows us to alerts based on better metrics
// like the age or count of dead-lettered messages.
resource "google_pubsub_subscription" "dead-letter-pull-sub" {
  name                       = google_pubsub_topic.dead-letter.name
  topic                      = google_pubsub_topic.dead-letter.name
  labels                     = local.merged_labels
  message_retention_duration = "86400s"

  // Never expire this subscription. Pub/Sub deletes subscriptions with no
  // subscriber activity after the expiration TTL, and nothing pulls from
  // this subscription in steady state, so any finite TTL means it silently
  // disappears about a day after creation. Messages published to a topic
  // with no subscriptions are dropped, and a deleted subscription leaves its
  // google_tags_tag_binding unreadable (403), which fails every plan.
  expiration_policy {
    ttl = ""
  }

  enable_message_ordering = true
}

// Grant the pubsub service account the ability to send to the dead-letter topic.
resource "google_pubsub_topic_iam_binding" "allow-pubsub-to-send-to-dead-letter" {
  topic = google_pubsub_topic.dead-letter.name

  role    = "roles/pubsub.publisher"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

// Configure the subscription to deliver the events matching our filter to this service
// using the above identity to authorize the delivery..
resource "google_pubsub_subscription" "this" {
  // Ensure the trampoline service is ready and Pub/Sub can mint OIDC tokens
  // for the delivery SA before creating the push subscription.
  depends_on = [
    module.this,
    google_service_account_iam_binding.allow-pubsub-to-mint-tokens,
  ]

  name   = "${var.name}-${random_string.delivery-suffix.result}"
  topic  = google_pubsub_topic.internal.id
  labels = local.merged_labels

  // TODO: Tune this and/or make it configurable?
  ack_deadline_seconds = 300

  push_config {
    push_endpoint = module.authorize-delivery.uri

    // Authenticate requests to this service using tokens minted
    // from the given service account.
    oidc_token {
      service_account_email = google_service_account.delivery.email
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
}

// Grant the pubsub service account the ability to Acknowledge messages on this "this" subscription.
resource "google_pubsub_subscription_iam_binding" "allow-pubsub-to-ack" {
  subscription = google_pubsub_subscription.this.name

  role    = "roles/pubsub.subscriber"
  members = ["serviceAccount:${google_project_service_identity.pubsub.email}"]
}

// Lookup the GCS service account.
data "google_storage_project_service_account" "gcs_account" {}

// Allow the GCS service account to publish to the internal topic.
resource "google_pubsub_topic_iam_binding" "binding" {
  topic   = google_pubsub_topic.internal.id
  role    = "roles/pubsub.publisher"
  members = ["serviceAccount:${data.google_storage_project_service_account.gcs_account.email_address}"]
}

// Creage the topic to receive the GCS events.
resource "google_pubsub_topic" "internal" {
  name   = "${var.name}-internal"
  labels = local.merged_labels

  // TODO: Tune this and/or make it configurable?
  message_retention_duration = "600s"

  message_storage_policy {
    allowed_persistence_regions = [local.region]
  }
}

// Create a notification to the topic.
resource "google_storage_notification" "notification" {
  bucket             = var.bucket
  payload_format     = "JSON_API_V1"
  topic              = google_pubsub_topic.internal.id
  event_types        = var.gcs_event_types
  object_name_prefix = var.object_name_prefix

  // We depend on the IAM binding granting the GCS service account pubsub.publisher
  // on the topic. GCP IAM is eventually consistent, and the GCS notification API
  // validates this permission at creation time, so we also depend on the trampoline
  // service to provide natural delay for IAM propagation (and to ensure the
  // processing pipeline is ready before we enable event delivery).
  // Without a replay, the push subscription would miss messages published
  // before it was created, so it comes first too.
  depends_on = [
    google_pubsub_topic_iam_binding.binding,
    google_pubsub_subscription.this,
    module.this,
  ]
}

// Authorize the trampoline service account to publish events.
module "trampoline-emits-events" {
  source = "../authorize-private-service"

  project_id = var.project_id
  region     = local.region
  name       = var.ingress.name

  service-account = google_service_account.service.email
}

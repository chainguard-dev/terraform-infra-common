// The BigQuery dataset that will hold the recorded cloudevents.
resource "google_bigquery_dataset" "this" {
  project    = var.project_id
  dataset_id = "cloudevents_${replace(var.name, "-", "_")}"
  location   = var.location
  labels     = local.merged_labels

  default_partition_expiration_ms = (var.retention-period) * 24 * 60 * 60 * 1000
}

// A BigQuery table for each of the cloudevent types with the specified
// schema for that type.
resource "google_bigquery_table" "types" {
  for_each = var.types

  project    = var.project_id
  dataset_id = google_bigquery_dataset.this.dataset_id
  table_id   = replace(each.key, ".", "_")
  schema     = each.value.schema
  labels     = local.merged_labels

  require_partition_filter = false

  time_partitioning {
    type  = "DAY"
    field = each.value.partition_field

    // A type with retention_period_days = 0 keeps its partitions forever, so
    // no expiration is set. The google provider treats expiration_ms as
    // Optional+Computed: writing 0 would plan a change on every run (the
    // API reports an unlimited expiration as absent, never as 0), and
    // leaving it null cannot clear an expiration a table already carries.
    // Switching an existing table to 0 therefore also needs the operator
    // to clear its current expiration once, out of band; see variables.tf.
    expiration_ms = (
      coalesce(each.value.retention_period_days, var.retention-period) == 0
      ? null
      : coalesce(each.value.retention_period_days, var.retention-period) * 24 * 60 * 60 * 1000
    )
  }

  clustering = each.value.clustering

  deletion_protection = each.value.append_only || coalesce(each.value.deletion_protection, var.deletion_protection)
}

// Create an identity that will be used to run the BQ DTS job,
// which we will grant the necessary permissions to.
resource "google_service_account" "import-identity" {
  project      = var.project_id
  account_id   = "${var.name}-import"
  display_name = "BigQuery import identity"
}

resource "google_project_iam_custom_role" "append-only-import" {
  count = anytrue([for cfg in values(var.types) : cfg.append_only]) ? 1 : 0

  project     = var.project_id
  role_id     = "${replace(var.name, "-", "_")}_append_import"
  title       = "${var.name} append-only import"
  description = "Lets the ${var.name} DTS import identity load into its append_only tables without dropping them or changing their schema, expiration or IAM."
  permissions = [
    "bigquery.tables.get",
    "bigquery.tables.updateData",
  ]
}

// Only the DTS import identity should ever write to our dataset's tables.
resource "google_bigquery_table_iam_binding" "import-writes-to-tables" {
  for_each = var.types

  project    = var.project_id
  dataset_id = google_bigquery_dataset.this.dataset_id
  table_id   = google_bigquery_table.types[each.key].table_id
  role       = each.value.append_only ? google_project_iam_custom_role.append-only-import[0].id : "roles/bigquery.admin"
  members    = ["serviceAccount:${google_service_account.import-identity.email}"]

  // A replaced table keeps its table_id, so nothing in this binding's
  // arguments changes, and without this trigger the new table has no grant
  // until the next apply. creation_time changes only when the table is
  // recreated, so an in-place schema change leaves the binding alone. A
  // reference to the whole table would also replace the binding on every
  // in-place update.
  //
  // Terraform destroys this binding before the table it depends on. On a
  // protected table the table's destroy then fails, and the import identity
  // has no grant on it until a later apply succeeds. So a replace needs
  // deletion_protection = false applied first, in a separate apply (see the
  // README). create_before_destroy here would spread to the table, whose
  // replacement would then collide on the same table_id.
  lifecycle {
    replace_triggered_by = [google_bigquery_table.types[each.key].creation_time]
  }
}

// The BigQuery Data Transfer Service jobs are the only things that should
// be reading from these buckets.
resource "google_storage_bucket_iam_binding" "import-reads-from-gcs-buckets" {
  for_each = var.regions

  bucket  = google_storage_bucket.recorder[each.key].name
  role    = "roles/storage.objectViewer"
  members = ["serviceAccount:${google_service_account.import-identity.email}"]
}

// The BQ DTS service account for this project is the only identity that should
// be able to create tokens as the identity we are assigning to the DTS job.
resource "google_service_account_iam_binding" "bq-dts-assumes-import-identity" {
  service_account_id = google_service_account.import-identity.name
  role               = "roles/iam.serviceAccountShortTermTokenMinter"
  members            = ["serviceAccount:service-${data.google_project.project.number}@gcp-sa-bigquerydatatransfer.iam.gserviceaccount.com"]
}

// The only identity that should be authorized to "act as" the import identity
// is the release automation that applies these terraform modules.
resource "google_service_account_iam_binding" "provisioner-acts-as-import-identity" {
  service_account_id = google_service_account.import-identity.name
  role               = "roles/iam.serviceAccountUser"
  members            = [var.provisioner]
}

// Create a BQ DTS job for each of the regions x types pulling from the appropriate buckets and paths.
resource "google_bigquery_data_transfer_config" "import-job" {
  for_each = local.regional-types

  // At creation time DTS checks that it can obtain a token as the import
  // identity, so both grants on that identity are prerequisites for the job.
  depends_on = [
    google_service_account_iam_binding.bq-dts-assumes-import-identity,
    google_service_account_iam_binding.provisioner-acts-as-import-identity,
  ]

  project              = var.project_id
  display_name         = "${var.name}-${each.key}"
  location             = google_bigquery_dataset.this.location // These must be colocated
  service_account_name = google_service_account.import-identity.email
  disabled             = false

  data_source_id         = "google_cloud_storage"
  schedule               = "every 15 minutes"
  destination_dataset_id = google_bigquery_dataset.this.dataset_id

  // TODO(mattmoor): Bring back pubsub notification.
  # notification_pubsub_topic = google_pubsub_topic.bq_notification[each.key].id
  params = {
    // The custom recorder writes files to {type}/{date}/{file}, while Pub/Sub writes to {type}/{file}.
    data_path_template              = local.use_custom_recorder ? "gs://${google_storage_bucket.recorder[each.value.region].name}/${each.value.type}/*/*" : "gs://${google_storage_bucket.recorder[each.value.region].name}/${each.value.type}/*"
    destination_table_name_template = google_bigquery_table.types[each.value.type].table_id
    file_format                     = "JSON"
    max_bad_records                 = 0
    delete_source_files             = false
    ignore_unknown_values           = var.ignore_unknown_values
  }

  lifecycle {
    ignore_changes = [
      # GCP manages the schedule_options start_time/end_time automatically
      schedule_options,
    ]
  }
}

locals {
  dts_alert_documentation = {
    for type, cfg in var.types : type => cfg.dts_alert_documentation != null ? cfg.dts_alert_documentation : var.dts_alert_documentation
  }
}

// Alert when no successful run in 30min, it should be successful every 15min
resource "google_monitoring_alert_policy" "bq_dts" {
  for_each = var.types

  // Close after 7 days
  alert_strategy {
    auto_close = "604800s"
  }

  combiner = "OR"

  severity = "ERROR"

  dynamic "conditions" {
    for_each = var.regions

    content {
      condition_absent {
        aggregations {
          alignment_period     = "1800s"
          cross_series_reducer = "REDUCE_MAX"
          per_series_aligner   = "ALIGN_MAX"
        }

        duration = "1800s"
        // config_id is the last value in the name, separated by '/'
        filter = <<EOT
        resource.type = "bigquery_dts_config"
        AND metric.type = "bigquerydatatransfer.googleapis.com/transfer_config/completed_runs"
        AND metric.labels.completion_state = "SUCCEEDED"
        AND metric.labels.run_cause = "AUTO_SCHEDULE"
        AND resource.labels.config_id = "${element(reverse(split("/", google_bigquery_data_transfer_config.import-job["${conditions.key}-${each.key}"].name)), 0)}"
        EOT

        trigger {
          count = "1"
        }
      }

      display_name = "BQ DTS Success : ${each.key} ${conditions.key}"
    }
  }

  display_name = "BQ DTS Success : ${each.key}"

  enabled = "true"
  project = var.project_id

  dynamic "documentation" {
    for_each = local.dts_alert_documentation[each.key] == "" ? [] : [local.dts_alert_documentation[each.key]]
    content {
      content   = documentation.value
      mime_type = "text/markdown"
    }
  }

  notification_channels = each.value.dts_notification_channels != null ? each.value.dts_notification_channels : var.notification_channels
}

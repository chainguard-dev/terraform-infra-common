terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 8.7.0"
    }
    google-beta = {
      source = "hashicorp/google-beta"
      # node_config.boot_disk (provisioned IOPS/throughput) arrived in
      # 6.48.0; node_config.flex_start in 6.32.0. max_run_duration is older.
      version = ">= 8.7.0"
    }
  }
}

# The default service account applied to all cluster node pools
resource "google_service_account" "cluster_default" {
  account_id   = "${var.name}${local.service_account_suffix}"
  display_name = "${var.name} GKE Default"
  project      = var.project
}

resource "google_project_iam_member" "cluster" {
  for_each = merge(
    # Read access to the project GCR. This is a project-level grant, so it
    # covers every bucket in the project; callers whose images come only
    # from Artifact Registry can drop it.
    var.grant_project_storage_object_viewer ? { "gcr" = "roles/storage.objectViewer" } : {},
    {
      # Read access to the project ACR
      "acr" = "roles/artifactregistry.reader"
      # Log writer access
      "log-writer" = "roles/logging.logWriter"
      # Metrics writer access
      "metrics-writer" = "roles/monitoring.metricWriter"
      # Monitoring viewer access
      "monitoring-viewer" = "roles/monitoring.viewer"
    },
    var.extra_roles,
  )

  project = var.project
  role    = each.value
  member  = "serviceAccount:${google_service_account.cluster_default.email}"
}

resource "google_service_account_iam_member" "terraform_gke_impersonation" {
  count              = var.service_account_impersonation_email == null ? 0 : 1
  service_account_id = google_service_account.cluster_default.id
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${var.service_account_impersonation_email}"
}

locals {
  // Default the node service account suffix to the region so clusters sharing
  // a project (e.g. the same name across regions) don't collide on this
  // project-global resource. Callers can override via var.service_account_suffix.
  service_account_suffix = var.service_account_suffix != null ? var.service_account_suffix : "-${var.region}"

  default_labels = {
    basename(abspath(path.module)) = var.name
    terraform-module               = basename(abspath(path.module))
  }

  // Extract the project that owns the VPC. When network is a full self_link
  // (projects/{project}/global/networks/...) the project is at index [1];
  // bare names imply the cluster's own project.
  network_project = length(split("/", var.network)) > 1 ? split("/", var.network)[1] : var.project

  squad_label = {
    "squad" = var.team
    "team"  = var.team
  }

  product_label = var.product != "" ? {
    product = var.product
  } : {}

  // Each pool's squad/team labels and node VM tags: the module-wide values
  // unless the pool overrides them.
  pool_squad_labels = {
    for name, p in var.pools : name => p.team == null ? local.squad_label : {
      "squad" = p.team
      "team"  = p.team
    }
  }
  # A pool's product applies after var.labels, so it replaces or clears a
  # product label the caller set module-wide.
  pool_resource_labels = {
    for name, p in var.pools : name => {
      for k, v in merge(
        local.default_labels,
        local.pool_squad_labels[name],
        local.product_label,
        var.labels,
        p.product == null || p.product == "" ? {} : { product = p.product },
      ) : k => v if !(k == "product" && p.product == "")
    }
  }
  # node_resource_manager_tags reaches auto-provisioned pools only with
  # auto-provisioning on, so a cluster that sets them for its fixed pools alone
  # plans no change.
  auto_provisioning_resource_manager_tags = var.cluster_autoscaling ? var.node_resource_manager_tags : {}

  pool_node_tags = {
    for name, p in var.pools : name => p.node_resource_manager_tags == null ? var.node_resource_manager_tags : p.node_resource_manager_tags
  }

  // Each pool's provisioning model, with the older spot boolean folded in.
  pool_models = {
    for name, p in var.pools : name => coalesce(p.provisioning_model, p.spot ? "spot" : "on-demand")
  }

  // Null keeps the allow-all entry, so existing callers that do not set the
  // input plan no change.
  master_authorized_networks = var.master_authorized_networks != null ? var.master_authorized_networks : [{
    display_name = "Everywhere"
    cidr_block   = "0.0.0.0/0"
  }]
}

resource "google_container_cluster" "this" {
  name    = var.name
  project = var.project

  network    = var.network
  subnetwork = var.subnetwork

  location       = var.region
  node_locations = var.zones

  deletion_protection = var.deletion_protection

  enable_intranode_visibility = true

  remove_default_node_pool = true
  initial_node_count       = 1

  resource_labels = merge(var.labels, var.cluster_labels)

  # Use Dataplane V2 (eBPF based networking)
  datapath_provider = "ADVANCED_DATAPATH"

  enable_fqdn_network_policy = var.enable_fqdn_network_policy

  networking_mode = "VPC_NATIVE"
  // When both names are null, GKE auto-allocates the secondary pod/service
  // ranges. On a Shared VPC the ranges are pre-created on the host subnet and
  // referenced by name, since GKE cannot create ranges on a subnet it does
  // not own.
  ip_allocation_policy {
    cluster_secondary_range_name  = var.cluster_secondary_range_name
    services_secondary_range_name = var.services_secondary_range_name
  }

  workload_identity_config {
    workload_pool = "${var.project}.svc.id.goog"
  }

  # Application-layer Secrets encryption. When a key is provided, GKE
  # envelope-encrypts Kubernetes Secret objects with the customer-managed key
  # before writing them to etcd. The GKE service agent must hold
  # roles/cloudkms.cryptoKeyEncrypterDecrypter on the key. Destroying the key
  # version while in use renders the cluster state DB undecryptable, so the key
  # must outlive the cluster.
  dynamic "database_encryption" {
    for_each = var.database_encryption_key == null ? [] : ["placeholder"]
    content {
      state    = "ENCRYPTED"
      key_name = var.database_encryption_key
    }
  }

  release_channel {
    # NOTE: Toggle to "RAPID" when we want to start playing with things like gcsfuse
    channel = var.release_channel
  }

  # Admission against the project's Binary Authorization policy. Emitted only
  # when set, so clusters that have not opted in keep their plan.
  dynamic "binary_authorization" {
    for_each = var.binary_authorization_evaluation_mode == null ? [] : [var.binary_authorization_evaluation_mode]
    content {
      evaluation_mode = binary_authorization.value
    }
  }

  # Confines GKE's automatic maintenance (control plane and node pool
  # upgrades, including surge drains) to a recurring window. Unset, GKE may
  # upgrade at any time of day.
  dynamic "maintenance_policy" {
    for_each = var.maintenance_recurring_window == null ? [] : [var.maintenance_recurring_window]
    content {
      recurring_window {
        start_time = maintenance_policy.value.start_time
        end_time   = maintenance_policy.value.end_time
        recurrence = maintenance_policy.value.recurrence
      }
    }
  }

  # Node pools are separate node_pool resources. This block configures only
  # the default pool GKE creates with the cluster, which
  # remove_default_node_pool then deletes. Without it that pool has Secure
  # Boot off, which constraints/compute.requireShieldedVm refuses, and runs
  # as the Compute Engine default service account, which the deployer would
  # need actAs on.
  dynamic "node_config" {
    for_each = var.secure_default_node_pool ? ["placeholder"] : []
    content {
      service_account = google_service_account.cluster_default.email
      shielded_instance_config {
        enable_secure_boot          = true
        enable_integrity_monitoring = true
      }
      workload_metadata_config {
        mode = "GKE_METADATA"
      }
      metadata = {
        disable-legacy-endpoints = "true"
        block-project-ssh-keys   = "true"
      }
    }
  }

  # Emitted when node auto-provisioning is enabled OR when an autoscaling
  # profile is set: the profile governs the standard per-node-pool cluster
  # autoscaler's binpacking and scale-down aggressiveness regardless of NAP,
  # so it must be settable with `enabled = false`. The resource_limits and
  # auto_provisioning_defaults sub-blocks configure NAP itself and are only
  # emitted when NAP is enabled.
  dynamic "cluster_autoscaling" {
    for_each = var.cluster_autoscaling == false && var.cluster_autoscaling_profile == null ? [] : ["placeholder"]

    content {
      enabled                       = var.cluster_autoscaling
      default_compute_class_enabled = var.default_compute_class_enabled
      dynamic "resource_limits" {
        for_each = var.cluster_autoscaling ? ["cpu"] : []
        content {
          resource_type = var.cluster_autoscaling_cpu_limits.resource_type
          minimum       = var.cluster_autoscaling_cpu_limits.minimum
          maximum       = var.cluster_autoscaling_cpu_limits.maximum
        }
      }
      dynamic "resource_limits" {
        for_each = var.cluster_autoscaling ? ["memory"] : []
        content {
          resource_type = var.cluster_autoscaling_memory_limits.resource_type
          minimum       = var.cluster_autoscaling_memory_limits.minimum
          maximum       = var.cluster_autoscaling_memory_limits.maximum
        }
      }
      dynamic "resource_limits" {
        for_each = var.cluster_autoscaling ? var.cluster_autoscaling_gpu_limits : []
        content {
          resource_type = resource_limits.value.resource_type
          minimum       = resource_limits.value.minimum
          maximum       = resource_limits.value.maximum
        }
      }
      dynamic "auto_provisioning_defaults" {
        for_each = var.cluster_autoscaling && var.cluster_autoscaling_provisioning_defaults != null ? ["placeholder"] : []

        content {
          service_account = google_service_account.cluster_default.email
          disk_size       = var.cluster_autoscaling_provisioning_defaults.disk_size
          disk_type       = var.cluster_autoscaling_provisioning_defaults.disk_type

          dynamic "shielded_instance_config" {
            for_each = var.cluster_autoscaling_provisioning_defaults.shielded_instance_config == null ? [] : ["placeholder"]

            content {
              enable_secure_boot          = var.cluster_autoscaling_provisioning_defaults.shielded_instance_config.enable_secure_boot
              enable_integrity_monitoring = var.cluster_autoscaling_provisioning_defaults.shielded_instance_config.enable_integrity_monitoring
            }
          }
          dynamic "management" {
            for_each = var.cluster_autoscaling_provisioning_defaults.management == null ? [] : ["placeholder"]

            content {
              auto_upgrade = var.cluster_autoscaling_provisioning_defaults.management.auto_upgrade
              auto_repair  = var.cluster_autoscaling_provisioning_defaults.management.auto_repair
            }
          }
        }
      }
      autoscaling_profile = var.cluster_autoscaling_profile
    }
  }

  # Network and Resource Manager tags for every node pool node
  # auto-provisioning creates, which var.pools can't reach. Omitted when neither
  # is set, so callers that set neither plan no change, and emptying both then
  # leaves the last tags on the pools. While either is set, the block holds
  # both, so emptying one of them clears it (see the variables' descriptions).
  dynamic "node_pool_auto_config" {
    for_each = length(var.auto_provisioning_network_tags) == 0 && length(local.auto_provisioning_resource_manager_tags) == 0 ? [] : ["placeholder"]
    content {
      resource_manager_tags = length(local.auto_provisioning_resource_manager_tags) == 0 ? null : local.auto_provisioning_resource_manager_tags
      dynamic "network_tags" {
        for_each = length(var.auto_provisioning_network_tags) == 0 ? [] : ["placeholder"]
        content {
          tags = var.auto_provisioning_network_tags
        }
      }
    }
  }

  # GitHub-hosted runners have no stable address range to list here, so a
  # caller that restricts this list moves its CI to the DNS endpoint below,
  # which authorizes by IAM rather than source address.
  master_authorized_networks_config {
    gcp_public_cidrs_access_enabled = var.gcp_public_cidrs_access_enabled

    dynamic "cidr_blocks" {
      for_each = local.master_authorized_networks
      content {
        display_name = cidr_blocks.value.display_name
        cidr_block   = cidr_blocks.value.cidr_block
      }
    }
  }

  dynamic "control_plane_endpoints_config" {
    for_each = var.dns_endpoint_allow_external_traffic == null ? [] : [var.dns_endpoint_allow_external_traffic]
    content {
      dns_endpoint_config {
        allow_external_traffic = control_plane_endpoints_config.value
      }
    }
  }

  private_cluster_config {
    enable_private_nodes = var.enable_private_nodes
    master_global_access_config {
      enabled = true
    }
    # This doesn't do what you think it does
    # private_endpoint_subnetwork = var.subnetwork
  }

  dns_config {
    # Enable more efficient DNS resolution by leveraging the GCP backplane (instead of kube-dns)
    # Technically this adds cloud DNS billing, but the cost is negligible
    # https://cloud.google.com/kubernetes-engine/docs/how-to/cloud-dns
    cluster_dns       = "CLOUD_DNS"
    cluster_dns_scope = "CLUSTER_SCOPE"
  }

  # TODO: These probably could be configurable
  addons_config {
    http_load_balancing {
      disabled = false
    }
    gke_backup_agent_config {
      enabled = false
    }
    config_connector_config {
      enabled = false
    }
    gcs_fuse_csi_driver_config {
      enabled = true
    }
    dns_cache_config {
      enabled = var.enable_dns_cache
    }
    dynamic "horizontal_pod_autoscaling" {
      for_each = var.disable_horizontal_pod_autoscaling != null ? ["placeholder"] : []
      content {
        disabled = var.disable_horizontal_pod_autoscaling
      }
    }
  }

  # Null leaves logging_config out of the request, so GKE's default applies
  # and a plan never shows drift from it. A list pins the components and makes
  # any difference from the live cluster visible in the plan.
  dynamic "logging_config" {
    for_each = var.logging_components == null ? [] : [var.logging_components]
    content {
      enable_components = logging_config.value
    }
  }

  monitoring_config {
    enable_components = var.monitoring_components
    managed_prometheus { enabled = true }

    dynamic "advanced_datapath_observability_config" {
      for_each = var.advanced_datapath_observability_config.enable ? ["placeholder"] : []

      content {
        enable_metrics = var.advanced_datapath_observability_config.enable_metrics
        enable_relay   = var.advanced_datapath_observability_config.enable_relay
      }
    }
  }

  # This can't hurt... right?
  cost_management_config {
    enabled = true
  }

  dynamic "resource_usage_export_config" {
    for_each = var.resource_usage_export_config.bigquery_dataset_id == "" ? [] : ["placeholder"]

    content {
      enable_network_egress_metering       = var.resource_usage_export_config.enable_network_egress_metering
      enable_resource_consumption_metering = var.resource_usage_export_config.enable_resource_consumption_metering
      bigquery_destination {
        dataset_id = var.resource_usage_export_config.bigquery_dataset_id
      }
    }
  }

  timeouts {
    create = "30m"
    update = "30m"
    delete = "30m"
  }

  lifecycle {
    # https://github.com/hashicorp/terraform-provider-google/issues/6901
    #
    # node_config describes the default pool, which is deleted at create.
    # GKE then reports the first remaining pool's config, or none, as the
    # cluster's, and node_config is ForceNew, so the next plan would replace
    # the cluster. A cluster with no node_config block reads it back as
    # computed and plans no change, so ignoring it changes no such plan.
    ignore_changes = [initial_node_count, node_config]
  }

  depends_on = [google_service_account_iam_member.terraform_gke_impersonation]
}

resource "terraform_data" "writable_cgroups" {
  for_each         = var.pools
  triggers_replace = each.value.writable_cgroups
}

resource "google_container_node_pool" "pools" {
  for_each = var.pools
  provider = google-beta

  lifecycle {
    # GKE cannot update this setting in place; retain the selected pool's name.
    replace_triggered_by = [terraform_data.writable_cgroups[each.key]]
  }

  name           = each.key
  cluster        = google_container_cluster.this.name
  project        = var.project
  location       = google_container_cluster.this.location
  node_locations = each.value.node_locations != null ? each.value.node_locations : var.zones

  # The provider computes this when unset, so a null keeps the plan of
  # every pool that does not set it.
  max_pods_per_node = each.value.max_pods_per_node

  dynamic "network_config" {
    for_each = each.value.network_config != null ? [1] : []
    content {
      enable_private_nodes = each.value.network_config.enable_private_nodes
      create_pod_range     = each.value.network_config.create_pod_range
      pod_ipv4_cidr_block  = each.value.network_config.pod_ipv4_cidr_block
      pod_range            = each.value.network_config.pod_range
    }
  }

  node_config {
    dynamic "containerd_config" {
      for_each = each.value.writable_cgroups ? [true] : []
      content {
        writable_cgroups { enabled = true }
      }
    }
    service_account = google_service_account.cluster_default.email
    image_type      = each.value.image_type
    machine_type    = each.value.machine_type
    workload_metadata_config {
      # Run the GKE metadata server on these nodes (required for workload identity)
      mode = "GKE_METADATA"
    }
    metadata = {
      disable-legacy-endpoints = true
      block-project-ssh-keys   = true
    }

    disk_type    = each.value.disk_type
    disk_size_gb = each.value.disk_size

    # Emitted only when a pod pids limit is set, so pools that do not ask
    # for one keep the plan they have. cpu_cfs_quota is written out at
    # GKE's default rather than left to the provider: an omitted bool in
    # this block has been sent as false, which would stop container CPU
    # limits being enforced on the pool.
    dynamic "kubelet_config" {
      for_each = each.value.pod_pids_limit != null ? [1] : []
      content {
        pod_pids_limit = each.value.pod_pids_limit
        cpu_cfs_quota  = true
      }
    }

    # Provisioned boot-disk performance rides the boot_disk block, which
    # the provider is migrating disk_type/disk_size_gb into as well; the
    # two spellings must agree while both are set, so the block repeats
    # them. Emitted only when performance is provisioned, so pools that
    # do not ask for it keep the plan they have.
    dynamic "boot_disk" {
      for_each = each.value.boot_disk_provisioned_iops != null || each.value.boot_disk_provisioned_throughput != null ? [1] : []
      content {
        disk_type              = each.value.disk_type
        size_gb                = each.value.disk_size
        provisioned_iops       = each.value.boot_disk_provisioned_iops
        provisioned_throughput = each.value.boot_disk_provisioned_throughput
      }
    }

    dynamic "ephemeral_storage_local_ssd_config" {
      for_each = each.value.ephemeral_storage_local_ssd_count > 0 ? [1] : []
      content {
        local_ssd_count = each.value.ephemeral_storage_local_ssd_count
      }
    }

    dynamic "guest_accelerator" {
      for_each = each.value.guest_accelerator != null ? each.value.guest_accelerator : []
      content {
        type  = guest_accelerator.value.type
        count = guest_accelerator.value.count

        dynamic "gpu_driver_installation_config" {
          for_each = guest_accelerator.value.gpu_driver_installation_config
          content {
            gpu_driver_version = gpu_driver_installation_config.value.gpu_driver_version
          }
        }
      }
    }

    # Don't set legacy scopes
    # oauth_scopes = []

    # Enable google vNIC driver
    gvnic {
      enabled = true
    }

    # Enable google container filesystem (required for image streaming)
    gcfs_config {
      enabled = true
    }

    dynamic "sandbox_config" {
      for_each = each.value.gvisor ? [1] : []
      content {
        sandbox_type = "gvisor"
      }
    }

    spot             = local.pool_models[each.key] == "spot"
    flex_start       = local.pool_models[each.key] == "flex-start"
    max_run_duration = each.value.max_run_duration
    labels           = each.value.labels
    tags             = each.value.tags
    resource_labels  = local.pool_resource_labels[each.key]

    # GKE applies these tags to each node VM. An empty map is null so
    # callers that set none plan no change.
    resource_manager_tags = length(local.pool_node_tags[each.key]) == 0 ? null : local.pool_node_tags[each.key]

    # Dynamic Workload Scheduler does not consume reservations.
    dynamic "reservation_affinity" {
      for_each = local.pool_models[each.key] == "flex-start" ? [1] : []
      content {
        consume_reservation_type = "NO_RESERVATION"
      }
    }

    dynamic "advanced_machine_features" {
      for_each = each.value.enable_nested_virtualization != null ? [1] : []
      content {
        threads_per_core             = 0 // Must be set, but we want the default.
        enable_nested_virtualization = each.value.enable_nested_virtualization
      }
    }

    shielded_instance_config {
      enable_secure_boot          = each.value.enable_secure_boot
      enable_integrity_monitoring = each.value.enable_integrity_monitoring
    }

    dynamic "taint" {
      for_each = each.value.taints
      content {
        key    = taint.value.key
        value  = taint.value.value
        effect = taint.value.effect
      }
    }
  }

  autoscaling {
    # Per-zone bounds unless the pool sets total ones; GKE refuses both.
    min_node_count       = each.value.total_min_node_count == null ? each.value.min_node_count : null
    max_node_count       = each.value.total_min_node_count == null ? each.value.max_node_count : null
    total_min_node_count = each.value.total_min_node_count
    total_max_node_count = each.value.total_max_node_count
    # The pool's own choice (null leaves GKE's default, BALANCED); GKE
    # requires ANY on flex-start pools.
    location_policy = local.pool_models[each.key] == "flex-start" ? "ANY" : each.value.location_policy
  }

  # Node upgrade strategy, emitted only when the pool sets upgrade_settings, so
  # a pool that does not keeps GKE's default surge upgrade and plans no change.
  # Surge counts go out for SURGE only; the variable validation refuses them
  # with BLUE_GREEN, where GKE ignores them. A Pod a PodDisruptionBudget
  # protects survives a blue-green drain until the blue pool is deleted after
  # node_pool_soak_duration, which is the grace period a caller with
  # long-running pods buys with this block.
  dynamic "upgrade_settings" {
    for_each = each.value.upgrade_settings != null ? [each.value.upgrade_settings] : []
    content {
      strategy        = upgrade_settings.value.strategy
      max_surge       = upgrade_settings.value.max_surge
      max_unavailable = upgrade_settings.value.max_unavailable
      dynamic "blue_green_settings" {
        for_each = upgrade_settings.value.blue_green_settings != null ? [upgrade_settings.value.blue_green_settings] : []
        content {
          node_pool_soak_duration = blue_green_settings.value.node_pool_soak_duration
          standard_rollout_policy {
            batch_node_count    = blue_green_settings.value.standard_rollout_policy.batch_node_count
            batch_percentage    = blue_green_settings.value.standard_rollout_policy.batch_percentage
            batch_soak_duration = blue_green_settings.value.standard_rollout_policy.batch_soak_duration
          }
        }
      }
    }
  }

  // Emitted only when set: a timeouts block added to a pool whose state has
  // none plans as an in-place update (no API call), so the default keeps
  // every existing caller's plan empty.
  dynamic "timeouts" {
    for_each = var.node_pool_timeouts == null ? [] : [var.node_pool_timeouts]
    content {
      create = timeouts.value.create
      update = timeouts.value.update
      delete = timeouts.value.delete
    }
  }

  management {
    # GKE requires auto-repair off on flex-start pools.
    auto_repair  = each.value.auto_repair && local.pool_models[each.key] != "flex-start"
    auto_upgrade = true
  }
}

# Allow GKE master to hit non 443 ports for webhook/admission controllers
#
# https://github.com/kubernetes/kubernetes/issues/79739
resource "google_compute_firewall" "master_webhook" {
  project = local.network_project
  network = var.network

  # Firewall rules are global, so include the region to keep the name unique
  # when multiple clusters share a project (e.g. same name across regions).
  name        = "${var.name}-${var.region}-master-webhook"
  description = "Allow GKE master to hit non 443 ports for webhook/admission controllers"
  direction   = "INGRESS"

  source_ranges = ["${google_container_cluster.this.endpoint}/32"]
  source_tags   = []
  target_tags   = ["gke-${google_container_cluster.this.name}"]

  allow {
    protocol = "tcp"
    ports = [
      "8443",
      "9443",
      "15017",
    ]
  }

  depends_on = [google_container_cluster.this]
}

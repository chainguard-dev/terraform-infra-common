variable "name" {
  type = string
}

variable "service_account_suffix" {
  type        = string
  default     = null
  description = "Suffix appended to var.name to form the node service account ID. When null (the default), uses the region as the suffix (e.g. \"-us-central1\") so clusters sharing a project (e.g. the same name across regions) don't collide on this project-global resource. Set explicitly to pin a specific service account ID."
}

variable "project" {
  type = string
}

variable "network" {
  description = "The network to deploy the cluster in."
  type        = string
}

variable "region" {
  type        = string
  description = "Always create a regional cluster since GKE doesn't charge differently for regional/zonal clusters. Rather, we configure the node locations using `var.zones`"
}



variable "team" {
  description = "Team label to apply to resources (replaces deprecated 'squad')."
  type        = string
}

variable "zones" {
  default     = null
  description = "If specified, will spread nodes across these zones"
  type        = list(string)
}

variable "subnetwork" {
  description = "The subnetwork to deploy the cluster in."
  type        = string
}

variable "cluster_secondary_range_name" {
  description = "Name of an existing subnet secondary range to use for Pods. When null, GKE auto-allocates a pod range. Required on a Shared VPC, where secondary ranges are pre-created on the host subnet and referenced by name (GKE cannot create ranges on a subnet it does not own)."
  type        = string
  default     = null
}

variable "services_secondary_range_name" {
  description = "Name of an existing subnet secondary range to use for Services. When null, GKE auto-allocates a service range. Required on a Shared VPC, where secondary ranges are pre-created on the host subnet and referenced by name."
  type        = string
  default     = null
}


variable "pools" {
  type = map(object({
    min_node_count = optional(number, 1)
    max_node_count = optional(number, 1)
    # Requires Linux cgroup v2 and GKE 1.34.1-gke.2541000+ on a new or
    # replacement pool. Changes replace the selected pool. Adopt this module
    # with the default false before enabling an existing pool; enabling during
    # initial adoption requires an explicit -replace for that pool.
    writable_cgroups = optional(bool, false)
    machine_type     = optional(string, "c3-standard-4")
    # Node image: "COS_CONTAINERD" (the default, Container-Optimized OS) or
    # "UBUNTU_CONTAINERD". Both run containerd and both ship on x86 and Arm.
    # They differ in the kernel: COS boots Google's kernel with a fixed LSM
    # list (no Landlock) and a verified read-only root, Ubuntu boots
    # Canonical's with its default LSM list (Landlock included) and a
    # writable root. Set Ubuntu only for a pool whose workload needs a
    # kernel feature COS leaves out. GKE Sandbox (gvisor) runs on COS only.
    # Changing it recreates the pool's nodes under its upgrade settings.
    image_type                        = optional(string, "COS_CONTAINERD")
    disk_type                         = optional(string, "pd-balanced")
    disk_size                         = optional(number, 100)
    ephemeral_storage_local_ssd_count = optional(number, 0)
    node_locations                    = optional(list(string), null)
    # Older spelling of provisioning_model = "spot".
    spot = optional(bool, false)
    # "on-demand" (the default), "spot", or "flex-start" (Dynamic Workload
    # Scheduler). max_run_duration is the flex-start node lifetime as a
    # seconds string ("57600s").
    provisioning_model           = optional(string, null)
    max_run_duration             = optional(string, null)
    gvisor                       = optional(bool, false)
    enable_nested_virtualization = optional(bool, null)
    enable_secure_boot           = optional(bool, false)
    enable_integrity_monitoring  = optional(bool, true)
    labels                       = optional(map(string), {})
    tags                         = optional(list(string), [])
    taints = optional(list(object({
      key    = string
      value  = string
      effect = string
    })), [])
    network_config = optional(object({
      enable_private_nodes = optional(bool, false)
      create_pod_range     = optional(bool, true)
      pod_ipv4_cidr_block  = optional(string, null)
      # Name of a secondary range on the cluster's subnetwork that this
      # pool's pods take their addresses from, in place of the cluster's
      # pod range. To use a range that already exists, set
      # create_pod_range = false with it; left true, GKE tries to create a
      # new range under that name. Null (the default) leaves the pool on the
      # cluster's pod range. GKE cannot move an existing pool to another
      # range, so changing it recreates the pool.
      pod_range = optional(string, null)
    }), null)
    # Most pods GKE schedules on each node of the pool. Null (the default)
    # leaves the cluster default, 110. GKE reserves each node a pod CIDR of
    # at least twice this many addresses, rounded up to a power of two, out
    # of the pod secondary range: 110 takes a /24, 64 a /25, 32 a /26, 16 a
    # /27. A pool whose nodes run few pods can set a lower value so the
    # same range fits more nodes. GKE accepts 8 to 512 on Standard clusters
    # and only on VPC-native ones, which this module always creates
    # (https://cloud.google.com/kubernetes-engine/docs/how-to/flexible-pod-cidr).
    # GKE cannot change it on an existing pool, so changing it recreates
    # the pool.
    max_pods_per_node = optional(number, null)
    # Most processes one pod on the pool may hold, enforced by the kubelet
    # on each pod's cgroup (podPidsLimit). Null (the default) emits no
    # kubelet_config and leaves GKE's default, which bounds nothing a pod
    # can hit. Set it on a pool that runs untrusted code so a fork bomb
    # ends at its pod and not at the node's pid space; GKE accepts 1024 to
    # 4194304. Changing it is a kubelet config update, which GKE applies
    # by re-creating the pool's nodes under its upgrade settings.
    pod_pids_limit = optional(number, null)
    guest_accelerator = optional(list(object({
      type  = string
      count = number
      gpu_driver_installation_config = optional(list(object({
        gpu_driver_version = string
      })), [])
    })), [])
    # Provisioned boot-disk performance, hyperdisk-balanced only. Unset
    # leaves the disk at its baseline (3,000 IOPS, 140 MiB/s). Set when
    # the boot disk carries the pods' ephemeral storage (emptyDirs,
    # writable layers) for a machine shape with no local SSD: the
    # baseline is per disk, not per vCPU, so a large node's pods share
    # it. Hyperdisk requires throughput <= IOPS / 4.
    boot_disk_provisioned_iops       = optional(number, null)
    boot_disk_provisioned_throughput = optional(number, null)
    # GKE node auto-repair, on by default. Turn it off for a pool whose
    # nodes can legitimately sit NotReady for close to GKE's ~10 minute
    # repair threshold (a bare-metal node rebooting during bring-up), where
    # a repair would recreate the node mid-boot. Always off on flex-start
    # pools, which GKE requires.
    auto_repair = optional(bool, true)
    # Autoscaling bounds for the whole pool rather than each zone. GKE's
    # min_node_count and max_node_count are PER ZONE, so a pool spanning
    # three zones with min_node_count = 1 keeps three nodes; set both of
    # these instead to bound the pool's total (e.g. exactly one always-on
    # node across its zones). When set they replace min_node_count and
    # max_node_count, which GKE refuses alongside them. Moving an existing
    # pool between the two forms is an in-place autoscaling update.
    total_min_node_count = optional(number, null)
    total_max_node_count = optional(number, null)
    # Which zones the autoscaler grows the pool in: "BALANCED" spreads
    # nodes evenly across the pool's zones, "ANY" picks whichever zone has
    # capacity. Null (the default) leaves GKE's default, BALANCED. ANY suits
    # a scarce machine type: under BALANCED a zone that keeps stocking out
    # is the one with the fewest nodes, so it is tried first on every
    # scale-up, and each failure costs a retry before another zone is used.
    # Flex-start pools always get ANY, which GKE requires.
    location_policy = optional(string, null)
    # This pool's node VM Resource Manager tags, in place of
    # var.node_resource_manager_tags. Null (the default) uses the module-wide
    # map; {} sets none. GKE rolls the pool's nodes to change them, so a pool
    # that cannot take a roll yet can keep its current tags here.
    node_resource_manager_tags = optional(map(string), null)
    # This pool's squad and team resource labels, in place of var.team. Null
    # (the default) uses var.team. Like the tags, changing a pool's labels
    # rolls its nodes.
    team = optional(string, null)
    # This pool's product resource label, in place of var.product and any
    # product in var.labels. Null (the default) leaves those; "" sets none.
    # Like the team, changing it rolls the pool's nodes.
    product = optional(string, null)
    # Node upgrade strategy. Null (the default) emits no upgrade_settings block,
    # so the pool keeps GKE's default surge upgrade (maxSurge 1, maxUnavailable
    # 0) and existing callers plan no change. strategy is "SURGE" or
    # "BLUE_GREEN". max_surge and max_unavailable apply to SURGE only, and at
    # least one of them must be above zero there. blue_green_settings is
    # required with BLUE_GREEN: node_pool_soak_duration is how long the drained
    # blue pool is kept before deletion (a seconds string such as "43200s", at
    # most "604800s"), and standard_rollout_policy drains the blue pool in
    # batches of batch_node_count nodes or batch_percentage (0 to 1) of the
    # pool, waiting batch_soak_duration between batches. GKE keeps a Pod a
    # PodDisruptionBudget protects through the blue-green drain and deletes it
    # only with the blue pool, so the soak is the grace period long-running
    # pods get. The green pool is created at the blue pool's size, so the
    # machine family needs quota for twice the pool's running nodes. The field
    # is Optional and Computed in the provider: a caller that once set it and
    # then drops the block keeps the old value in state, so a caller that
    # wants a real rollback renders the surge default explicitly instead.
    upgrade_settings = optional(object({
      strategy        = optional(string, "SURGE")
      max_surge       = optional(number, null)
      max_unavailable = optional(number, null)
      blue_green_settings = optional(object({
        node_pool_soak_duration = optional(string, null)
        standard_rollout_policy = object({
          batch_node_count    = optional(number, null)
          batch_percentage    = optional(number, null)
          batch_soak_duration = optional(string, null)
        })
      }), null)
    }), null)
  }))

  validation {
    condition     = alltrue([for name, p in var.pools : contains(["COS_CONTAINERD", "UBUNTU_CONTAINERD"], p.image_type)])
    error_message = "image_type must be \"COS_CONTAINERD\" or \"UBUNTU_CONTAINERD\"; the module supports only containerd node images."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : !(p.gvisor && p.image_type != "COS_CONTAINERD")])
    error_message = "gvisor = true needs image_type = \"COS_CONTAINERD\": GKE Sandbox runs only on Container-Optimized OS nodes."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.provisioning_model == null || contains(["on-demand", "spot", "flex-start"], p.provisioning_model)])
    error_message = "provisioning_model must be \"on-demand\", \"spot\", or \"flex-start\"."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : !(p.spot && p.provisioning_model != null && p.provisioning_model != "spot")])
    error_message = "spot = true means provisioning_model = \"spot\". A pool cannot set spot with a different provisioning_model."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.max_run_duration == null || p.provisioning_model == "flex-start"])
    error_message = "max_run_duration is only valid with provisioning_model = \"flex-start\"."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : (p.boot_disk_provisioned_iops == null && p.boot_disk_provisioned_throughput == null) || p.disk_type == "hyperdisk-balanced"])
    error_message = "boot_disk_provisioned_iops / boot_disk_provisioned_throughput are only valid with disk_type = \"hyperdisk-balanced\"."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : try(p.max_pods_per_node >= 8 && p.max_pods_per_node <= 512 && floor(p.max_pods_per_node) == p.max_pods_per_node, p.max_pods_per_node == null)])
    error_message = "max_pods_per_node must be null or an integer from 8 to 512, GKE's bounds for a Standard node pool."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : try(p.pod_pids_limit >= 1024 && p.pod_pids_limit <= 4194304 && floor(p.pod_pids_limit) == p.pod_pids_limit, p.pod_pids_limit == null)])
    error_message = "pod_pids_limit must be null or an integer from 1024 to 4194304, GKE's bounds for a pod pids limit."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.location_policy == null || contains(["BALANCED", "ANY"], coalesce(p.location_policy, "BALANCED"))])
    error_message = "location_policy must be null, \"BALANCED\", or \"ANY\"."
  }

  validation {
    condition = alltrue(flatten([
      for name, p in var.pools : [
        for key, value in(p.node_resource_manager_tags == null ? {} : p.node_resource_manager_tags) :
        can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
      ]
    ]))
    error_message = "A pool's node_resource_manager_tags keys must be tagKeys/<numeric-id> and values must be tagValues/<numeric-id>."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : (p.total_min_node_count == null) == (p.total_max_node_count == null)])
    error_message = "total_min_node_count and total_max_node_count must be set together: GKE takes a pool's bounds either per zone or in total, not a mix."
  }

  # try(): an unset pair compares null and is valid; the pairing rule
  # above catches a half-set one.
  validation {
    condition     = alltrue([for name, p in var.pools : try(p.total_min_node_count >= 0 && p.total_min_node_count <= p.total_max_node_count, true)])
    error_message = "total_min_node_count must be between 0 and total_max_node_count."
  }
  validation {
    condition     = alltrue([for name, p in var.pools : p.upgrade_settings == null ? true : contains(["SURGE", "BLUE_GREEN"], p.upgrade_settings.strategy)])
    error_message = "upgrade_settings.strategy must be \"SURGE\" or \"BLUE_GREEN\"."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.upgrade_settings == null ? true : (p.upgrade_settings.strategy == "BLUE_GREEN") == (p.upgrade_settings.blue_green_settings != null)])
    error_message = "upgrade_settings.blue_green_settings is required with strategy = \"BLUE_GREEN\" and must be omitted with \"SURGE\"."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.upgrade_settings == null ? true : p.upgrade_settings.strategy != "BLUE_GREEN" ? true : p.upgrade_settings.max_surge == null && p.upgrade_settings.max_unavailable == null])
    error_message = "upgrade_settings.max_surge and max_unavailable apply to strategy = \"SURGE\" only."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.upgrade_settings == null ? true : p.upgrade_settings.strategy != "SURGE" ? true : coalesce(p.upgrade_settings.max_surge, 0) + coalesce(p.upgrade_settings.max_unavailable, 0) > 0])
    error_message = "upgrade_settings with strategy = \"SURGE\" needs max_surge or max_unavailable above zero."
  }

  validation {
    condition     = alltrue([for name, p in var.pools : p.upgrade_settings == null ? true : p.upgrade_settings.blue_green_settings == null ? true : (p.upgrade_settings.blue_green_settings.standard_rollout_policy.batch_node_count != null) != (p.upgrade_settings.blue_green_settings.standard_rollout_policy.batch_percentage != null)])
    error_message = "standard_rollout_policy needs exactly one of batch_node_count or batch_percentage."
  }
}

variable "extra_roles" {
  type        = map(string)
  default     = {}
  description = "Extra roles to add to the cluster's default service account"
}

variable "grant_project_storage_object_viewer" {
  type        = bool
  default     = true
  description = "Whether to grant the node service account roles/storage.objectViewer at the project level. The grant covers every bucket in the project, Terraform state buckets included. Image pulls, including gcr.io hosts served by Artifact Registry, need only roles/artifactregistry.reader, which the module grants separately. The default stays true within this major version so existing callers keep their reads; set false unless something on the nodes reads GCS as the node service account."
}

variable "release_channel" {
  type        = string
  default     = "REGULAR"
  description = "GKE release channel"
}

variable "binary_authorization_evaluation_mode" {
  type        = string
  default     = null
  description = "Binary Authorization evaluation mode. PROJECT_SINGLETON_POLICY_ENFORCE admits a pod only when the project's Binary Authorization policy allows the image of each entry in its containers and ephemeralContainers, in that policy's enforcement mode (dry-run logs and admits). GKE does not check init container images. DISABLED turns admission checks off. Null (the default) emits no binary_authorization block, so callers that do not set it plan no change. The project needs binaryauthorization.googleapis.com enabled before a cluster sets PROJECT_SINGLETON_POLICY_ENFORCE."

  validation {
    condition     = var.binary_authorization_evaluation_mode == null ? true : contains(["DISABLED", "PROJECT_SINGLETON_POLICY_ENFORCE"], var.binary_authorization_evaluation_mode)
    error_message = "binary_authorization_evaluation_mode must be null, \"DISABLED\", or \"PROJECT_SINGLETON_POLICY_ENFORCE\"."
  }
}

variable "cluster_autoscaling" {
  type        = bool
  default     = false
  description = "Enabling of node auto-provisioning"
}

variable "cluster_autoscaling_cpu_limits" {
  type = object({
    resource_type = optional(string, "cpu")
    minimum       = optional(number, 4)
    maximum       = optional(number, 10)
  })
  default     = {}
  description = "Cluster autoscaling cpu limits"
}

variable "cluster_autoscaling_memory_limits" {
  type = object({
    resource_type = optional(string, "memory"),
    minimum       = optional(number, 8)
    maximum       = optional(number, 80)
  })
  default     = null
  description = "Cluster autoscaling memory limits"
}

variable "cluster_autoscaling_provisioning_defaults" {
  type = object({
    disk_size = optional(number, null)
    disk_type = optional(string, null)
    shielded_instance_config = optional(object({
      enable_secure_boot          = optional(bool, null)
      enable_integrity_monitoring = optional(bool, null)
    }), null)
    management = optional(object({
      auto_upgrade = optional(bool, null)
      auto_repair  = optional(bool, null)
    }), null)
  })
  default     = null
  description = "Cluster autoscaling provisioning defaults"
}

variable "auto_provisioning_network_tags" {
  type        = list(string)
  default     = []
  nullable    = false
  description = "Network tags GKE applies to the nodes of every pool node auto-provisioning creates (node_pool_auto_config.network_tags), such as a tag a firewall rule or route selects. Fixed pools take theirs from var.pools. Empty (the default) sets none. While node_resource_manager_tags reach auto-provisioned pools, emptying this list removes the pools' network tags, and so does setting those Resource Manager tags on a cluster whose network tags were set outside Terraform. With neither set, the block is omitted, so emptying both leaves GKE's last tags on the pools and Terraform plans no change. To remove them then, run gcloud container clusters update --autoprovisioning-network-tags=\"\"."
}

variable "cluster_autoscaling_profile" {
  type        = string
  default     = null
  description = "Cluster autoscaler profile (BALANCED or OPTIMIZE_UTILIZATION). Governs the standard per-node-pool cluster autoscaler, so it is settable independently of node auto-provisioning (var.cluster_autoscaling)."
}

variable "maintenance_recurring_window" {
  type = object({
    start_time = string
    end_time   = string
    recurrence = string
  })
  default     = null
  description = "Recurring maintenance window for automatic upgrades: RFC 3339 start_time and end_time (their times of day and length define each occurrence) and an RFC 5545 RRULE recurrence, e.g. FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR. GKE requires at least 48 hours of availability in any 32 days, in windows of 4 hours or more. Null (the default) sets no window, so GKE may upgrade at any time."
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Toggle to prevent accidental deletion of resources."
}

variable "enable_private_nodes" {
  type        = bool
  default     = false
  description = "Enable private nodes by default"
}

variable "master_authorized_networks" {
  description = "Source CIDR blocks the control plane's public IP endpoint accepts. Null (the default) keeps the historical single entry, 0.0.0.0/0. An empty list admits no public source, so clients outside the cluster VPC reach the API only through the DNS endpoint (dns_endpoint_allow_external_traffic). Clients on the cluster VPC use the private endpoint (output cluster_private_endpoint)."
  type = list(object({
    cidr_block   = string
    display_name = string
  }))
  default = null

  validation {
    condition     = var.master_authorized_networks == null ? true : alltrue([for n in var.master_authorized_networks : can(cidrhost(n.cidr_block, 0))])
    error_message = "Every master_authorized_networks cidr_block must be a CIDR such as 203.0.113.0/24."
  }

  # Left null, gcp_public_cidrs_access_enabled keeps GKE's setting, which is
  # true on existing clusters, so a restricted list would still admit every
  # Google Cloud address.
  validation {
    condition     = var.master_authorized_networks == null || var.gcp_public_cidrs_access_enabled != null
    error_message = "Set gcp_public_cidrs_access_enabled (true or false) whenever master_authorized_networks is set."
  }
}

variable "gcp_public_cidrs_access_enabled" {
  description = "Whether Google Cloud's public IP ranges, which include any project's Compute Engine and Cloud Run egress addresses, may reach the control plane's public IP endpoint regardless of master_authorized_networks. Null (the default) leaves GKE's setting as it is, and is allowed only while master_authorized_networks is null. Set false next to a restricted master_authorized_networks, or the restriction admits every Google Cloud tenant. GKE keeps the last value applied, so returning the input to null does not revert it; set the value you want instead."
  type        = bool
  default     = null
}

variable "dns_endpoint_allow_external_traffic" {
  description = "Whether the control plane's DNS endpoint (output cluster_dns_endpoint, *.gke.goog) accepts clients outside the cluster VPC. The endpoint checks container.clusters.connect on the caller's Google identity before it forwards the request to the API server, so it needs no source allowlist and suits CI runners without stable addresses. Null (the default) emits no control_plane_endpoints_config block, so callers that do not set it plan no change. GKE keeps the last value applied, so returning the input to null does not revert it; set false to close the endpoint to external clients."
  type        = bool
  default     = null
}

variable "labels" {
  description = "Labels to apply to the gke resources."
  type        = map(string)
  default     = {}
}

variable "cluster_labels" {
  description = "Labels set only on the cluster's resource_labels; never passed to node pools."
  type        = map(string)
  default     = {}
}

variable "resource_usage_export_config" {
  description = "Config for exporting resource usage."
  type = object({
    bigquery_dataset_id                  = optional(string, "")
    enable_network_egress_metering       = optional(bool, false)
    enable_resource_consumption_metering = optional(bool, true)
  })
  default = {}
}

variable "logging_components" {
  type        = list(string)
  default     = null
  description = "GKE components whose logs reach Cloud Logging (logging_config.enable_components), for example [\"SYSTEM_COMPONENTS\", \"WORKLOADS\"]. Null (the default) sends no logging_config, so GKE's default applies and Terraform does not plan drift from it."

  validation {
    condition = var.logging_components == null ? true : alltrue([
      for c in var.logging_components : contains(["SYSTEM_COMPONENTS", "WORKLOADS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER", "KCP_CONNECTION", "KCP_SSHD", "KCP_HPA"], c)
    ])
    error_message = "logging_components takes the GKE API names: SYSTEM_COMPONENTS, WORKLOADS, APISERVER, SCHEDULER, CONTROLLER_MANAGER, KCP_CONNECTION, KCP_SSHD, KCP_HPA."
  }
}

variable "monitoring_components" {
  type        = list(string)
  default     = ["SYSTEM_COMPONENTS", "APISERVER", "SCHEDULER", "CONTROLLER_MANAGER", "STORAGE", "POD"]
  nullable    = false
  description = "GKE components whose metrics reach Cloud Monitoring (monitoring_config.enable_components). Null takes the default. Managed Prometheus stays enabled either way."
}

variable "advanced_datapath_observability_config" {
  description = "Config for Advanced Datapath Monitoring."
  type = object({
    enable         = optional(bool, false)
    enable_metrics = optional(bool, true)
    enable_relay   = optional(bool, true)
  })
  default = {}
}

variable "secure_default_node_pool" {
  type        = bool
  default     = false
  description = "Whether the temporary default node pool, which GKE creates with the cluster and the module then deletes, runs as the module's node service account with Secure Boot, integrity monitoring and the GKE metadata server. Set it where the project's folder enforces constraints/compute.requireShieldedVm, which refuses the pool's instances, and so the cluster create, while Secure Boot is off. Unset, the pool runs as the Compute Engine default service account, so the deployer also needs actAs on that account; set, it needs actAs only on the node service account (see service_account_impersonation_email). Takes effect only when the cluster is created: Terraform ignores later changes to it, because the default pool is gone by then."
}

variable "service_account_impersonation_email" {
  type        = string
  default     = null
  description = "Service account email impersonation for the service account created by this module."
}

variable "product" {
  description = "Product label to apply to the service."
  type        = string
  default     = "unknown"
}

variable "default_compute_class_enabled" {
  default     = false
  type        = bool
  description = "Specifies whether default compute class behavior is enabled. If enabled, cluster autoscaler will use Compute Class with name default for all the workloads, if not overridden."
}

variable "disable_horizontal_pod_autoscaling" {
  description = "Whether to disable the HPA addon on this cluster. When true, the metrics-server is not deployed and HPA resources will not function."
  type        = bool
  default     = null
}

variable "cluster_autoscaling_gpu_limits" {
  description = "GPU resource limits for cluster autoscaling NAP. Each entry specifies a GPU resource type and its min/max limits."
  type = list(object({
    resource_type = string
    minimum       = number
    maximum       = number
  }))
  default = []
}

variable "enable_fqdn_network_policy" {
  description = "Enable FQDN-based network policies on Dataplane V2 clusters. When true, the FQDNNetworkPolicy CRD (networking.gke.io/v1alpha1) becomes available for restricting pod egress to specific domains."
  type        = bool
  default     = false
}

variable "enable_dns_cache" {
  description = "Enable the NodeLocal DNSCache addon. Reduces external DNS lookup latency and load on kube-dns by caching responses on each node."
  type        = bool
  default     = false
}

variable "database_encryption_key" {
  description = "Cloud KMS key resource ID for application-layer Secrets encryption (e.g. projects/P/locations/L/keyRings/R/cryptoKeys/K). When null (default), Secrets use Google-managed etcd encryption only. The GKE service agent must hold roles/cloudkms.cryptoKeyEncrypterDecrypter on the key, and the key must outlive the cluster."
  type        = string
  default     = null
}

variable "resource_manager_tags" {
  description = "Resource Manager tags to bind to the GKE cluster, as tagKeys/<id> => tagValues/<id>."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.resource_manager_tags :
      can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "resource_manager_tags keys must be tagKeys/<numeric-id> and values must be tagValues/<numeric-id>."
  }
}

variable "node_resource_manager_tags" {
  description = "Resource Manager tags GKE applies to the node VMs of each pool that sets no node_resource_manager_tags of its own, as tagKeys/<id> => tagValues/<id>. A pool's own map replaces this one, and {} sets none on that pool. With cluster_autoscaling on, they also go on every pool node auto-provisioning creates after they're set (node_pool_auto_config.resource_manager_tags). Unlike auto_provisioning_network_tags, GKE doesn't add them to auto-provisioned pools that already exist, so those keep their tags until node auto-provisioning replaces them. While auto_provisioning_network_tags is set, emptying this map removes them from those pools. With neither set, emptying both leaves GKE's last tags there. Distinct from resource_manager_tags, which binds to the cluster only. Empty (the default) sets none."
  type        = map(string)
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for key, value in var.node_resource_manager_tags :
      can(regex("^tagKeys/[0-9]+$", key)) && can(regex("^tagValues/[0-9]+$", value))
    ])
    error_message = "node_resource_manager_tags keys must be tagKeys/<numeric-id> and values must be tagValues/<numeric-id>."
  }
}

variable "node_pool_timeouts" {
  description = "How long Terraform waits for a node pool create, update, or delete before giving up. null (the default) emits no timeouts block, so the google provider's own 30 minute defaults apply and callers that leave this unset plan no change. Setting it plans a one-time in-place update on each pool that adds the block to state and makes no API call. Raise update and delete where a pool hosts pods a PodDisruptionBudget protects: GKE holds each node's drain for up to an hour on the surge strategy, and a pool on the blue-green strategy holds its blue pool through the whole node_pool_soak_duration, so a Terraform change that recreates nodes (machine type, disk size or type, image type) outlasts 30 minutes, the apply fails, and the GKE operation keeps running until the next apply reports it as already in progress. Duration strings such as \"4h\"; an attribute left null keeps the provider default."
  type = object({
    create = optional(string)
    update = optional(string)
    delete = optional(string)
  })
  default = null
}

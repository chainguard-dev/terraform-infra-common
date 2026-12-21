# `regional-service`

This module provisions a regionalizied Cloud Run service. The simplest example
service can be seen here:

```hcl
// Create a network with several regional subnets
module "networking" {
  source = "chainguard-dev/common/infra//modules/networking"

  name       = "my-networking"
  project_id = var.project_id
  regions    = [...]
}

module "foo-service" {
  source = "chainguard-dev/common/infra//modules/regional-service"

  project_id = var.project_id
  name       = "foo"
  regions    = module.networking.regional-networks

  service_account = google_service_account.foo.email
  containers = {
    "foo" = {
      image = "..."
      ports = [{ container_port = 8080 }]
    }
  }

  // Add your notification channels for alerting (required)
  notification_channels = []
}
```

The module is intended to encapsulate Chainguard best practices around deploying
Cloud Run services including:

- More secure default for ingress
- More secure default for egress
- Intentionally not exposing a `uri` output (use
  [`authorize-private-service`](../authorize-private-service/README.md))
- Requiring a service-account name to run as (so as not to use the default
  compute service account!)
- Running an `otel-collector` sidecar container that can collect and publish
  telemetry data from out services (for use with the dashboard modules).
  The sidecar scrapes every 30 seconds by default (it scraped every 10 seconds
  before), so PromQL `rate()` and `increase()` windows over its metrics should
  be at least `[2m]`. Set `scrape_interval = "10s"` to keep 10 second
  resolution.

For the most part, we have tried to expose a roughly compatible shape to the
cloud run v2 service itself, with one primary change:

1. In addition to `env` we support `regional-env`, where the value is a map from
   region to regional value. This can be used to pass different environment
   values to services based on the region they are running in (e.g.
   `cloudevent-broker` ingress endpoint or another regionalized service's
   localized URI).

To require Google sign-in and allow specific users or Google groups, set
`iap_members` on the service module:

```hcl
iap_members = [
  "user:alice@example.com",
  "group:developers@example.com",
]
```

A non-empty set enables IAP and manages its service agent and service-scoped
IAM grants in every region. It suppresses the public invoker grant without
requiring `require_authenticated_invocations`. Ingress restrictions still apply;
use `INGRESS_TRAFFIC_ALL` for direct browser access to the service URL. Do not
also enable IAP on a load balancer in front of this service.

An empty set (the default) disables IAP and restores the usual invocation
policy, including public invocation when permitted by ingress and
`require_authenticated_invocations`. The shared IAP API remains enabled when
this opt-in is removed. Access inherited from parent IAM policies still applies.
For external users or projects outside a Google organization, configure the
[Google OAuth setup](https://cloud.google.com/run/docs/securing/identity-aware-proxy-cloud-run)
separately.

To put a service behind IAP with no standing access, so that access comes only
from parent policies such as a time-bound PAM grant, set `iap_enabled = true`
and leave `iap_members` empty. The module still owns the service's
`roles/iap.httpsResourceAccessor` binding, so it grants no member and removes
any out-of-band grant on the service at the next apply.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_google"></a> [google](#requirement\_google) | >= 8.7.0 |
| <a name="requirement_google-beta"></a> [google-beta](#requirement\_google-beta) | >= 8.7.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | >= 8.7.0 |
| <a name="provider_google-beta"></a> [google-beta](#provider\_google-beta) | >= 8.7.0 |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_slo"></a> [slo](#module\_slo) | ../slo | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [google-beta_google_project_service_identity.iap](https://registry.terraform.io/providers/hashicorp/google-beta/latest/docs/resources/google_project_service_identity) | resource |
| [google_cloud_run_v2_service.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/cloud_run_v2_service) | resource |
| [google_cloud_run_v2_service_iam_member.iap-invoker](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/cloud_run_v2_service_iam_member) | resource |
| [google_cloud_run_v2_service_iam_member.public-services-are-unauthenticated](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/cloud_run_v2_service_iam_member) | resource |
| [google_iap_web_cloud_run_service_iam_binding.access](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/iap_web_cloud_run_service_iam_binding) | resource |
| [google_project_iam_member.metrics-writer](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_project_iam_member.observability](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_project_iam_member.profiler-writer](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_project_iam_member.trace-writer](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_iam_member) | resource |
| [google_project_service.iap](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [google_tags_location_tag_binding.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_location_tag_binding) | resource |
| [google_project.project](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/project) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_containers"></a> [containers](#input\_containers) | The containers to run in the service.  Each container will be run in each region. | <pre>map(object({<br/>    image   = string<br/>    command = optional(list(string), [])<br/>    args    = optional(list(string), [])<br/>    ports = optional(list(object({<br/>      name           = optional(string, "http1")<br/>      container_port = number<br/>    })), [])<br/>    resources = optional(<br/>      object(<br/>        {<br/>          limits = optional(object(<br/>            {<br/>              cpu    = string<br/>              memory = string<br/>            }<br/>          ), null)<br/>          cpu_idle          = optional(bool)<br/>          startup_cpu_boost = optional(bool, true)<br/>        }<br/>      ),<br/>      {}<br/>    )<br/>    env = optional(list(object({<br/>      name  = string<br/>      value = optional(string)<br/>      value_source = optional(object({<br/>        secret_key_ref = object({<br/>          secret  = string<br/>          version = string<br/>        })<br/>      }), null)<br/>    })), [])<br/>    regional-env = optional(list(object({<br/>      name  = string<br/>      value = map(string)<br/>    })), [])<br/>    regional-cpu-idle = optional(map(bool), {})<br/>    volume_mounts = optional(list(object({<br/>      name       = string<br/>      mount_path = string<br/>    })), [])<br/>    startup_probe = optional(object({<br/>      initial_delay_seconds = optional(number)<br/>      // GCP Terraform provider defaults differ from Cloud Run defaults.<br/>      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe<br/>      period_seconds    = optional(number, 240)<br/>      timeout_seconds   = optional(number, 240)<br/>      failure_threshold = optional(number, 1)<br/>      http_get = optional(object({<br/>        path = string<br/>        port = optional(number)<br/>      }), null)<br/>      tcp_socket = optional(object({<br/>        port = optional(number)<br/>      }), null)<br/>      grpc = optional(object({<br/>        service = optional(string)<br/>        port    = optional(number)<br/>      }), null)<br/>    }))<br/>    liveness_probe = optional(object({<br/>      initial_delay_seconds = optional(number)<br/>      // GCP Terraform provider defaults differ from Cloud Run defaults.<br/>      // See https://cloud.google.com/run/docs/configuring/healthchecks#tcp-startup-probe<br/>      period_seconds    = optional(number, 240)<br/>      timeout_seconds   = optional(number, 240)<br/>      failure_threshold = optional(number, 1)<br/>      http_get = optional(object({<br/>        path = string<br/>        port = optional(number)<br/>      }), null)<br/>      tcp_socket = optional(object({<br/>        port = optional(number)<br/>      }), null)<br/>      grpc = optional(object({<br/>        service = optional(string)<br/>        port    = optional(number)<br/>      }), null)<br/>    }))<br/>  }))</pre> | n/a | yes |
| <a name="input_custom_audiences"></a> [custom\_audiences](#input\_custom\_audiences) | Optional list of custom audiences accepted by the Cloud Run service's ID-token<br/>validation, in addition to the service's default *.run.app URL. Required for<br/>services reached by a non-run.app hostname or IP (e.g. behind an internal HTTP<br/>ALB / Private Service Connect) where callers cannot use the run.app URL as the<br/>token audience. Empty leaves custom audiences unset. | `list(string)` | `[]` | no |
| <a name="input_default_uri_disabled"></a> [default\_uri\_disabled](#input\_default\_uri\_disabled) | Turn off the default run.app URL of the service in every region, so it answers<br/>only through load balancers and domain mappings. Cloud Run counts every VM,<br/>pod, and Google service in the project as internal on the run.app URL, so a<br/>service meant to answer only through its internal load balancer (for example a<br/>private-service-connect producer) needs this to keep those callers off the<br/>side door. The uris output still reports the URL, which no longer resolves. | `bool` | `false` | no |
| <a name="input_deletion_protection"></a> [deletion\_protection](#input\_deletion\_protection) | Whether to enable delete protection for the service. | `bool` | `true` | no |
| <a name="input_egress"></a> [egress](#input\_egress) | Which type of egress traffic to send through the VPC.<br/><br/>- ALL\_TRAFFIC sends all traffic through regional VPC network<br/>- PRIVATE\_RANGES\_ONLY sends only traffic to private IP addresses through regional VPC network | `string` | `"ALL_TRAFFIC"` | no |
| <a name="input_enable_observability_iam"></a> [enable\_observability\_iam](#input\_enable\_observability\_iam) | Whether this module grants the service account the observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent) on the project. Set false when the caller manages these grants itself, e.g. a service account shared across multiple services, where per-service grants would create overlapping non-authoritative IAM members that revoke each other on destroy. | `bool` | `true` | no |
| <a name="input_enable_otel_sidecar"></a> [enable\_otel\_sidecar](#input\_enable\_otel\_sidecar) | Enable otel sidecar for metrics. Enabled by default, should only be disabled for exceptional cases. | `bool` | `true` | no |
| <a name="input_enable_profiler"></a> [enable\_profiler](#input\_enable\_profiler) | Enable cloud profiler. | `bool` | `false` | no |
| <a name="input_execution_environment"></a> [execution\_environment](#input\_execution\_environment) | The execution environment for the service | `string` | `"EXECUTION_ENVIRONMENT_GEN2"` | no |
| <a name="input_iap_enabled"></a> [iap\_enabled](#input\_iap\_enabled) | Enable Identity-Aware Proxy on every regional service even when iap\_members is<br/>empty. IAP is also enabled whenever iap\_members is non-empty. With no members,<br/>the module still owns the service's roles/iap.httpsResourceAccessor binding,<br/>so no member holds standing IAP access to the service and any out-of-band<br/>grant on it is removed at the next apply; access then comes only from parent<br/>policies, for example a time-bound PAM grant. | `bool` | `false` | no |
| <a name="input_iap_members"></a> [iap\_members](#input\_iap\_members) | IAM members allowed to access the service through Identity-Aware Proxy, for<br/>example user:alice@example.com or group:developers@example.com. A non-empty<br/>set enables IAP on every regional service, grants these members<br/>roles/iap.httpsResourceAccessor, grants the IAP service agent roles/run.invoker,<br/>and suppresses the public invoker grant regardless of require\_authenticated\_invocations.<br/>An empty set disables IAP and preserves the existing invocation policy,<br/>unless iap\_enabled is set.<br/>The module enables the project IAP API without disabling it on removal and<br/>creates its service agent. Google OAuth setup for external users or projects<br/>outside an organization must be configured separately. Inherited IAP access<br/>at the project or organization level still applies. | `set(string)` | `[]` | no |
| <a name="input_ingress"></a> [ingress](#input\_ingress) | Which type of ingress traffic to accept for the service.<br/><br/>- INGRESS\_TRAFFIC\_ALL accepts all traffic, enabling the public .run.app URL for the service<br/>- INGRESS\_TRAFFIC\_INTERNAL\_LOAD\_BALANCER accepts traffic only from a load balancer<br/>- INGRESS\_TRAFFIC\_INTERNAL\_ONLY accepts internal traffic only | `string` | `"INGRESS_TRAFFIC_INTERNAL_ONLY"` | no |
| <a name="input_keep_go_metrics"></a> [keep\_go\_metrics](#input\_keep\_go\_metrics) | Go runtime (go\_*) and process (process\_*) series to export from the metrics targets. The sidecar drops every go\_* and process\_* series by default; the names listed here are kept and the rest are still dropped. | `list(string)` | `[]` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels to apply to the service. | `map(string)` | `{}` | no |
| <a name="input_launch_stage"></a> [launch\_stage](#input\_launch\_stage) | The launch stage of the Cloud Run service (e.g. BETA to leverage features like disk volumes). | `string` | `"GA"` | no |
| <a name="input_manage_traffic"></a> [manage\_traffic](#input\_manage\_traffic) | Whether Terraform owns the service's traffic split.<br/><br/>Cloud Run's traffic field is Optional+Computed, so leaving it undeclared (the<br/>default) lets an out-of-band `gcloud run services update-traffic` pin survive<br/>every subsequent apply: new revisions keep deploying but never serve. Setting<br/>this declares 100% to the latest ready revision, which reverts such a pin on<br/>the next apply and keeps it reverted. | `bool` | `false` | no |
| <a name="input_name"></a> [name](#input\_name) | n/a | `string` | n/a | yes |
| <a name="input_network_tags"></a> [network\_tags](#input\_network\_tags) | Optional network tags on the service's direct VPC egress, in every region that<br/>uses network\_interfaces. Egress VPC firewall rules can target the service by<br/>these tags.<br/><br/>A region present in regional-connector egresses through the connector, so these<br/>tags do not apply to its traffic. Null leaves the service untagged. | `list(string)` | `null` | no |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | List of notification channels to alert. | `list(string)` | n/a | yes |
| <a name="input_observability_role"></a> [observability\_role](#input\_observability\_role) | Fully-qualified id of a single role (e.g. from the observability-role module) to grant the service account in place of the three built-in observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent). Collapsing to one role keeps large projects under the 1,500-member IAM policy limit. | `string` | `null` | no |
| <a name="input_otel_collector_image"></a> [otel\_collector\_image](#input\_otel\_collector\_image) | The otel collector sidecar image. Cloud Run pulls it directly, so it must be in Artifact Registry (including gcr.io), or public on Docker Hub or GHCR; a cgr.dev image needs an Artifact Registry remote repository. Pin it by digest, since Cloud Run resolves a tag on every deploy. The bundled scrape config enables native histogram scraping by default, which needs opentelemetry-collector-contrib v0.142.0 or later; older collectors reject the config at startup. | `string` | `"chainguard/opentelemetry-collector-contrib:latest@sha256:14515b5ab8053fa9f330cd6d855b25e5a7d6cbe0aad75d5df17d5a113d5c604f"` | no |
| <a name="input_otel_resources"></a> [otel\_resources](#input\_otel\_resources) | The resource clause for otel sidecar container. | <pre>object({<br/>    limits = optional(object(<br/>      {<br/>        cpu    = string<br/>        memory = string<br/>      }<br/>    ), null)<br/>    cpu_idle          = optional(bool)<br/>    startup_cpu_boost = optional(bool)<br/>  })</pre> | <pre>{<br/>  "limits": {<br/>    "cpu": "250m",<br/>    "memory": "512Mi"<br/>  }<br/>}</pre> | no |
| <a name="input_product"></a> [product](#input\_product) | Product label to apply to the service. | `string` | `""` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_project_number"></a> [project\_number](#input\_project\_number) | Optional project number of project\_id, used to build tag binding parents. When<br/>set, the module does not read the google\_project data source. Pass it when a<br/>caller uses a module-level depends\_on, which would otherwise defer the data<br/>source to apply and force every tag binding to be replaced. Must be known at<br/>plan time (for example the number of an existing project read from a<br/>`google_project` data source with no `depends_on`); leave it unset when the<br/>project is created in the same apply. | `string` | `null` | no |
| <a name="input_regional-connector"></a> [regional-connector](#input\_regional-connector) | Optional per-region Serverless VPC Access connector, keyed by region name, as a<br/>fully qualified id: projects/<project>/locations/<region>/connectors/<name>.<br/><br/>A region present in this map egresses through that connector instead of direct<br/>VPC egress, so its network\_interfaces are omitted (Cloud Run accepts one or the<br/>other). Regions absent from the map are unchanged.<br/><br/>Needed when the VPC and Cloud NAT live in a different project than the service:<br/>Cloud NAT does not translate direct VPC egress across a project boundary, so<br/>regional-egress = ALL\_TRAFFIC alone blackholes that region's public egress. A<br/>connector is backed by GCE VMs in the VPC's project, which its NAT does<br/>translate. | `map(string)` | `{}` | no |
| <a name="input_regional-egress"></a> [regional-egress](#input\_regional-egress) | Optional per-region override of var.egress, keyed by region name. A region<br/>present in this map uses its value; regions absent fall back to var.egress.<br/>Use this to route a single region's public egress through the VPC (e.g. for a<br/>stable Cloud NAT egress IP) without changing the others. Values must be one of<br/>ALL\_TRAFFIC or PRIVATE\_RANGES\_ONLY. | `map(string)` | `{}` | no |
| <a name="input_regional-scaling"></a> [regional-scaling](#input\_regional-scaling) | Per-region overrides of scaling, keyed by region name. Each field set here replaces the same field of scaling in that region only; unset fields and regions absent from the map keep scaling. max\_instance\_request\_concurrency is not overridable per region. | <pre>map(object({<br/>    min_instances         = optional(number)<br/>    max_instances         = optional(number)<br/>    service_max_instances = optional(number)<br/>  }))</pre> | `{}` | no |
| <a name="input_regional-volumes"></a> [regional-volumes](#input\_regional-volumes) | The volumes to make available to the containers in the service for mounting. | <pre>list(object({<br/>    name = string<br/>    gcs = optional(map(object({<br/>      bucket        = string<br/>      read_only     = optional(bool, true)<br/>      mount_options = optional(list(string), [])<br/>    })), {})<br/>    nfs = optional(map(object({<br/>      server    = string<br/>      path      = string<br/>      read_only = optional(bool, true)<br/>    })), {})<br/>  }))</pre> | `[]` | no |
| <a name="input_regions"></a> [regions](#input\_regions) | A map from region names to a network and subnetwork.  A service will be created in each region configured to egress the specified traffic via the specified subnetwork. | <pre>map(object({<br/>    network = string<br/>    subnet  = string<br/>  }))</pre> | n/a | yes |
| <a name="input_request_timeout_seconds"></a> [request\_timeout\_seconds](#input\_request\_timeout\_seconds) | The timeout for requests to the service, in seconds. | `number` | `300` | no |
| <a name="input_require_authenticated_invocations"></a> [require\_authenticated\_invocations](#input\_require\_authenticated\_invocations) | When true, do not grant `roles/run.invoker` to `allUsers` even when ingress<br/>allows non-internal traffic. Use this for services that are publicly reachable<br/>but should be gated by Cloud Run IAM (e.g. an admin dashboard accessed via<br/>`gcloud run services proxy` and restricted to an engineering group). The<br/>caller is responsible for granting `roles/run.invoker` to the appropriate<br/>principals.<br/><br/>Default `false` preserves the existing behavior, where non-internal ingress<br/>implies a load balancer handles authentication and the service is publicly<br/>invokable. | `bool` | `false` | no |
| <a name="input_resource_manager_tags"></a> [resource\_manager\_tags](#input\_resource\_manager\_tags) | Resource Manager tags to bind to each Cloud Run service, as tagKeys/<id> => tagValues/<id>. | `map(string)` | `{}` | no |
| <a name="input_scaling"></a> [scaling](#input\_scaling) | The scaling configuration for the service. max\_instances bounds each revision individually; service\_max\_instances additionally bounds all revisions receiving traffic combined, which Cloud Run requires when per-instance ephemeral disk reservations must fit the regional quota across rollouts. | <pre>object({<br/>    min_instances                    = optional(number, 0)<br/>    max_instances                    = optional(number, 100)<br/>    service_max_instances            = optional(number)<br/>    max_instance_request_concurrency = optional(number)<br/>  })</pre> | `{}` | no |
| <a name="input_scrape_interval"></a> [scrape\_interval](#input\_scrape\_interval) | How often the otel sidecar scrapes the metrics targets, as a Prometheus duration. PromQL rate() and increase() windows over these metrics should span at least four intervals. | `string` | `"30s"` | no |
| <a name="input_scrape_native_histograms"></a> [scrape\_native\_histograms](#input\_scrape\_native\_histograms) | Scrape native (exponential) histograms from metrics targets. Requires opentelemetry-collector-contrib v0.142.0 or later. Set to false when pinning otel\_collector\_image to an older collector, which rejects the scrape keys at startup. | `bool` | `true` | no |
| <a name="input_service_account"></a> [service\_account](#input\_service\_account) | The service account as which to run the service. | `string` | n/a | yes |
| <a name="input_slo"></a> [slo](#input\_slo) | Configuration for setting up SLO for the cloud run service | <pre>object({<br/>    enable          = optional(bool, false)<br/>    enable_alerting = optional(bool, false)<br/>    success = optional(object(<br/>      {<br/>        multi_region_goal = optional(number, 0.999)<br/>        per_region_goal   = optional(number, 0.999)<br/>      }<br/>    ), null)<br/>    monitor_gclb = optional(bool, false)<br/>    alerting = optional(object(<br/>      {<br/>        threshold = optional(number, 10)<br/>        duration  = optional(string, "0s")<br/>        severity  = optional(string, null)<br/>        # Single-region services get identical multi-region and per-region<br/>        # alerts; burn rate over the 60m lookback is also independent of the<br/>        # rolling period, so the 07d and 30d policies fire together. These<br/>        # knobs let such services alert once per incident instead of 4x.<br/>        per_region_alerts = optional(bool, true)<br/>        rolling_periods   = optional(list(string), ["07", "30"])<br/>      }<br/>    ), {})<br/>  })</pre> | `{}` | no |
| <a name="input_team"></a> [team](#input\_team) | Team label to apply to resources (replaces deprecated 'squad'). | `string` | n/a | yes |
| <a name="input_volumes"></a> [volumes](#input\_volumes) | The volumes to make available to the containers in the service for mounting. | <pre>list(object({<br/>    name = string<br/>    empty_dir = optional(object({<br/>      medium     = optional(string, "MEMORY")<br/>      size_limit = optional(string, "2G")<br/>    }))<br/>    secret = optional(object({<br/>      secret = string<br/>      items = list(object({<br/>        version = string<br/>        path    = string<br/>      }))<br/>    }))<br/>    cloud_sql_instance = optional(object({<br/>      instances = list(string)<br/>    }))<br/>  }))</pre> | `[]` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_access_policy"></a> [access\_policy](#output\_access\_policy) | Regional ingress, VPC egress, and invocation policy managed by this module; excludes out-of-band IAM grants. |
| <a name="output_containers"></a> [containers](#output\_containers) | Rendered regional container configuration, including environment and secret references. |
| <a name="output_custom_audiences"></a> [custom\_audiences](#output\_custom\_audiences) | Per region, the audiences Cloud Run accepts on ID tokens besides the service's run.app URLs; null when none are set. |
| <a name="output_locations"></a> [locations](#output\_locations) | n/a |
| <a name="output_name"></a> [name](#output\_name) | The service name, which every region shares. Read off the services, so a resource that names the service is created after it. |
| <a name="output_names"></a> [names](#output\_names) | n/a |
| <a name="output_network_tags"></a> [network\_tags](#output\_network\_tags) | Network tags on each region's direct VPC egress interface, keyed by region. An untagged region and a region in regional-connector report null. |
| <a name="output_request_concurrency"></a> [request\_concurrency](#output\_request\_concurrency) | Rendered requests one instance serves at once, keyed by region. Cloud Run computes it when scaling leaves max\_instance\_request\_concurrency unset. |
| <a name="output_scaling"></a> [scaling](#output\_scaling) | Rendered revision and service instance limits, keyed by region. |
| <a name="output_tag_binding_parents"></a> [tag\_binding\_parents](#output\_tag\_binding\_parents) | Resource parent of each Cloud Run service tag binding, keyed by region/tag key. |
| <a name="output_tag_bindings"></a> [tag\_bindings](#output\_tag\_bindings) | Cloud Run tag binding parents, values and locations, keyed by region/tag key. |
| <a name="output_uris"></a> [uris](#output\_uris) | n/a |
<!-- END_TF_DOCS -->

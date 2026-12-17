# `cron`

This module provisions a cron job running a custom Go application in one region.

Execution image tracking covers built application image references. Directly configured sidecar images are not included; callers that need them to trigger execution must include their pinned image reference in the custom trigger inputs. Mutable-tag content changes are not detected by a configuration fingerprint.

A cron job can be defined as a simple Go program, with as little code as:

```go
import "log"

func main() {
    log.Println("hello")
}
```

> See our [example](./example/).

The Go code is built and signed using the `ko` and `cosign` providers. The
simplest example service can be seen here:

```terraform
module "cron" {
  source  = "chainguard-dev/common/infra//modules/cron"

  name       = "example"
  project_id = var.project_id
  region     = "us-central1" # Optional, defaults to "us-east4".
  schedule   = "*/8 * * * *"  # Every 8 minutes.

  importpath  = "github.com/chainguard-dev/terraform-infra-common/cron/example"
  working_dir = path.module
}
```

> See our [example](./example/).

For a new job using Cloud Run execution overrides, set `container_name` to an
explicit application container name before creating the job. The default is
null, letting Cloud Run assign the name. This does not name the optional
observability sidecar.

Container names are ignored on subsequent Terraform updates. Setting or changing
`container_name` on an existing job does not rename its container or produce a
name-change plan diff; execution overrides must use the deployed name. To use a
different name, create a new job through Terraform and migrate callers to it.

## Passing additional configuration

You can pass additional configuration to your custom cron jobs via environment
variables passed to the application. These can be specified in the module:

```terraform
  env = {
    "FOO" : "bar"
  }
```

> See our [example](./example/).

or as from a secret in Google Secret Manager:

```terraform
  secret_env = {
    "FOO" : "secret_name_in_secret_manager"
  }
```

## Success Alerting Configuration

The module supports alerting when jobs fail to complete successfully, using GCP Cloud Monitoring's metric absence detection. This monitors the `run.googleapis.com/job/completed_execution_count` metric filtered by `result = "succeeded"`.

### Alert Variables

- **`success_alert_alignment_period_seconds`**: The time window to check for successful executions (default: 0 = disabled)
  - This is the "alignment period" in GCP monitoring terms - how far back to look for successful executions
  - Must be ≤ 20 hours (72000 seconds)

- **`success_alert_duration_seconds`**: How long the absence must persist before alerting (default: 0 = uses alignment period value)
  - This is the "trigger absence time" in GCP monitoring terms - how long to wait before firing the alert
  - When unset or 0, defaults to the same value as `success_alert_alignment_period_seconds` for backward compatibility
  - Must be between 120 seconds (the GCP minimum for an absence condition) and 23.5 hours when explicitly set
  - When it is 0, `success_alert_alignment_period_seconds` becomes the duration, so the alignment period must then be 0 (no alert) or at least 120 seconds

### Alert Behavior

> **⚠️ Important**: The alert will **not** fire until the job has completed successfully at least once. This is a GCP metric-absence condition requirement - the metric must exist (have been written at least once) before its absence can be detected. After initial deployment, ensure your job runs successfully at least once to enable alerting.

The alert triggers when:
1. No successful job executions occur within the alignment period window
2. This absence persists for the specified duration
3. At least one successful execution has occurred previously (required by GCP's metric-absence conditions)

### Configuration Patterns

#### 1. Fast Detection (Duration < Alignment)
Use when you need quick alerts while checking a broader time window:

```terraform
module "critical_cron" {
  source = "../modules/cron"

  schedule = "0 * * * *"  # Hourly

  # Check 2-hour window but alert after just 30 minutes
  success_alert_alignment_period_seconds = 7200   # 2 hours
  success_alert_duration_seconds         = 1800   # 30 minutes

  # Alert fires if no success in past 2 hours, detected within 30 minutes
}
```

#### 2. Noise Reduction (Duration > Alignment)
Use to avoid alerts from transient failures:

```terraform
module "batch_cron" {
  source = "../modules/cron"

  schedule = "*/15 * * * *"  # Every 15 minutes

  # Check 30-minute window but wait 1 hour before alerting
  success_alert_alignment_period_seconds = 1800   # 30 minutes
  success_alert_duration_seconds         = 3600   # 1 hour

  # Tolerates brief outages, only alerts on extended failures
}
```

#### 3. Traditional/Simple (Duration = Alignment)
For backward compatibility or when both values should match:

```terraform
module "standard_cron" {
  source = "../modules/cron"

  schedule = "0 */4 * * *"  # Every 4 hours

  # Both alignment and duration use same value
  success_alert_alignment_period_seconds = 21600  # 6 hours
  # success_alert_duration_seconds not set (defaults to alignment value)
}
```

#### 4. Daily Jobs with Variable Timing
For jobs that run once daily but may have scheduling variance:

```terraform
module "daily_backup" {
  source = "../modules/cron"

  schedule = "0 2 * * *"  # Daily at 2 AM

  # 6-hour window for completion, 8-hour tolerance for delays
  success_alert_alignment_period_seconds = 21600  # 6 hours
  success_alert_duration_seconds         = 28800  # 8 hours

  # Accounts for both execution time variance and potential scheduling delays
}
```

### Important Considerations

1. **GCP Limits**: The combined alert horizon (alignment_period + duration) must not exceed 25 hours
2. **Initial Data Required**: The alert won't trigger if the job has never run successfully at least once
3. **Auto-close**: Incidents automatically close after 1 hour when successful executions resume
4. **Minimum Values**: Set alignment period ≥ your cron schedule interval to avoid false positives

### Backward Compatibility

This feature maintains full backward compatibility:
- Existing configurations work unchanged
- When `success_alert_duration_seconds` is not set or is 0, it defaults to `success_alert_alignment_period_seconds`
- No breaking changes for current module users

<!-- BEGIN_TF_DOCS -->
## Requirements

No requirements.

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | n/a |
| <a name="provider_null"></a> [null](#provider\_null) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_impl"></a> [impl](#module\_impl) | ../regional-go-cron | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [google_project_service.cloud_run_api](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [google_project_service.cloudscheduler](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [null_resource.exec](https://registry.terraform.io/providers/hashicorp/null/latest/docs/resources/resource) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_args"></a> [args](#input\_args) | Override the container args (CMD). | `list(string)` | `[]` | no |
| <a name="input_base_image"></a> [base\_image](#input\_base\_image) | The base image that will be used to build the container image. | `string` | `"cgr.dev/chainguard/static:latest-glibc@sha256:bf639cba19ba56329e6907ac26a7afcdde57a80b6aa66d5100da6883196e6b82"` | no |
| <a name="input_command"></a> [command](#input\_command) | Override the container entrypoint command. | `list(string)` | `[]` | no |
| <a name="input_container_name"></a> [container\_name](#input\_container\_name) | Optional application container name, honored only when the job is created. Null lets Cloud Run assign the name. Later changes are ignored; execution overrides must use the deployed name. | `string` | `null` | no |
| <a name="input_cpu"></a> [cpu](#input\_cpu) | The CPU limit for the job. | `string` | `"1000m"` | no |
| <a name="input_deletion_protection"></a> [deletion\_protection](#input\_deletion\_protection) | Whether to enable delete protection for the service. | `bool` | `true` | no |
| <a name="input_enable_observability_iam"></a> [enable\_observability\_iam](#input\_enable\_observability\_iam) | Whether this module grants the service account the observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent) on the project. Set false when the caller manages these grants itself, e.g. a service account shared across multiple services, where per-service grants would create overlapping non-authoritative IAM members that revoke each other on destroy. | `bool` | `true` | no |
| <a name="input_enable_otel_sidecar"></a> [enable\_otel\_sidecar](#input\_enable\_otel\_sidecar) | Enable otel sidecar for metrics | `bool` | `true` | no |
| <a name="input_env"></a> [env](#input\_env) | A map of custom environment variables (e.g. key=value) | `map(string)` | `{}` | no |
| <a name="input_exec"></a> [exec](#input\_exec) | Whether to execute job on modify. | `bool` | `false` | no |
| <a name="input_exec_additional_triggers"></a> [exec\_additional\_triggers](#input\_exec\_additional\_triggers) | Extra execution change signals, preserving the selected default or custom triggers. Keys must not overlap the existing execution trigger keys. | `map(string)` | `{}` | no |
| <a name="input_exec_include_image_refs"></a> [exec\_include\_image\_refs](#input\_exec\_include\_image\_refs) | Retain container image changes alongside custom exec\_triggers. False preserves the existing custom-trigger behavior. The image\_refs key is reserved when enabled. | `bool` | `false` | no |
| <a name="input_exec_triggers"></a> [exec\_triggers](#input\_exec\_triggers) | Values whose change re-runs the exec'd job. Empty (the default) re-runs whenever a container image or the job's env, secret\_env, command, args, volumes or volume\_mounts change. Set it when the job's work is keyed to something narrower — a schema file's hash, a list of grantees — so a rebuild that changes none of it does not re-execute (and, with exec\_wait, does not hold the apply). | `map(string)` | `{}` | no |
| <a name="input_exec_wait"></a> [exec\_wait](#input\_exec\_wait) | Whether the apply blocks until the exec'd job execution completes. When false, the apply only waits for the execution to be created, and a failed run does not fail the apply — pair with failed\_execution\_alert so failures are seen at all. | `bool` | `true` | no |
| <a name="input_execution_environment"></a> [execution\_environment](#input\_execution\_environment) | The execution environment to use for the job. | `string` | `"EXECUTION_ENVIRONMENT_GEN2"` | no |
| <a name="input_failed_execution_alert"></a> [failed\_execution\_alert](#input\_failed\_execution\_alert) | Alert whenever a job execution completes as failed. Unlike the success-absence alert, this fits jobs with no fixed schedule (e.g. exec-on-apply jobs). | `bool` | `false` | no |
| <a name="input_failed_execution_alert_documentation"></a> [failed\_execution\_alert\_documentation](#input\_failed\_execution\_alert\_documentation) | Markdown documentation attached to the failed-execution alert. Shown in the incident and notification (e.g. a runbook or a Logs Explorer link). Empty (default) attaches none, which is the same shape as success\_alert\_documentation -- but the two alerts differ in who is likely to need it. A job with no fixed schedule reaches on-call only when someone ran it deliberately, so the receiver may be the one person who knows least about why it exists. | `string` | `""` | no |
| <a name="input_importpath"></a> [importpath](#input\_importpath) | The import path that contains the cron application. Leave empty to run the unmodified base image as the application: for example, when running an `apko`-built image. This works by skipping the `ko` build and just use the base image directly in the cron job. A digest must be specified in this case. | `string` | `""` | no |
| <a name="input_invokers"></a> [invokers](#input\_invokers) | List of iam members invoker perimssions to invoke the job. | `list(string)` | `[]` | no |
| <a name="input_ko_build_env"></a> [ko\_build\_env](#input\_ko\_build\_env) | A list of custom environment variables to pass to the ko build. | `list(string)` | `[]` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels to apply to the job. | `map(string)` | `{}` | no |
| <a name="input_launch_stage"></a> [launch\_stage](#input\_launch\_stage) | The launch stage of the Cloud Run job (e.g. BETA to leverage features like disk volumes). | `string` | `"GA"` | no |
| <a name="input_max_retries"></a> [max\_retries](#input\_max\_retries) | The maximum number of times to retry the job. | `number` | `3` | no |
| <a name="input_memory"></a> [memory](#input\_memory) | The memory limit for the job. | `string` | `"512Mi"` | no |
| <a name="input_name"></a> [name](#input\_name) | Name to prefix to created resources. | `string` | n/a | yes |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | List of notification channels to alert. | `list(string)` | n/a | yes |
| <a name="input_observability_role"></a> [observability\_role](#input\_observability\_role) | Fully-qualified id of a single role (e.g. from the observability-role module) to grant the service account in place of the three built-in observability roles (monitoring.metricWriter, cloudtrace.agent, cloudprofiler.agent). Collapsing to one role keeps large projects under the 1,500-member IAM policy limit. | `string` | `null` | no |
| <a name="input_otel_collector_image"></a> [otel\_collector\_image](#input\_otel\_collector\_image) | The otel collector sidecar image. Cloud Run pulls it directly, so it must be in Artifact Registry (including gcr.io), or public on Docker Hub or GHCR; a cgr.dev image needs an Artifact Registry remote repository. Pin it by digest, since Cloud Run resolves a tag on every deploy. The bundled scrape config enables native histogram scraping by default, which needs opentelemetry-collector-contrib v0.142.0 or later; older collectors reject the config at startup. | `string` | `"chainguard/opentelemetry-collector-contrib:latest@sha256:14515b5ab8053fa9f330cd6d855b25e5a7d6cbe0aad75d5df17d5a113d5c604f"` | no |
| <a name="input_otel_resources"></a> [otel\_resources](#input\_otel\_resources) | The resource clause for the otel sidecar container, passed to regional-go-cron. When null, the sidecar gets 250m CPU and 512Mi memory, with its CPU raised as needed to bring the task to the 1 vCPU total that Cloud Run jobs require. | <pre>object({<br/>    limits = optional(object(<br/>      {<br/>        cpu    = string<br/>        memory = string<br/>      }<br/>    ), null)<br/>  })</pre> | `null` | no |
| <a name="input_parallelism"></a> [parallelism](#input\_parallelism) | The number of parallel jobs to run. Must be <= task\_count | `number` | `1` | no |
| <a name="input_paused"></a> [paused](#input\_paused) | Whether the cron scheduler is paused or not. | `bool` | `false` | no |
| <a name="input_product"></a> [product](#input\_product) | Product label to apply to the service. | `string` | `""` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | The project that will host the cron job. | `string` | n/a | yes |
| <a name="input_project_number"></a> [project\_number](#input\_project\_number) | Forwarded to regional-go-cron. Optional project number used to build tag binding parents so the google_project data source is not read. Pass it when a caller uses a module-level depends_on. Must be known at plan time (for example the number of an existing project read from a `google_project` data source with no `depends_on`); leave it unset when the project is created in the same apply. | `string` | `null` | no |
| <a name="input_region"></a> [region](#input\_region) | The region to run the job. | `string` | `"us-east4"` | no |
| <a name="input_resource_manager_tag_values"></a> [resource\_manager\_tag\_values](#input\_resource\_manager\_tag\_values) | Forwarded to regional-go-cron. Resource Manager tag values to bind to the job, as a label chosen by the caller => tagValues/<id>. Unlike resource\_manager\_tags, the values may be created in the same apply, because only the labels name the bindings. A label names one binding per region, so renaming a label replaces its bindings. | `map(string)` | `{}` | no |
| <a name="input_resource_manager_tags"></a> [resource\_manager\_tags](#input\_resource\_manager\_tags) | Forwarded to regional-go-cron. Resource Manager tags to bind to the job, as tagKeys/<id> => tagValues/<id>. | `map(string)` | `{}` | no |
| <a name="input_schedule"></a> [schedule](#input\_schedule) | The cron schedule on which to run the job. | `string` | n/a | yes |
| <a name="input_scrape_native_histograms"></a> [scrape\_native\_histograms](#input\_scrape\_native\_histograms) | Scrape native (exponential) histograms from metrics targets. Requires opentelemetry-collector-contrib v0.142.0 or later. Set to false when pinning otel\_collector\_image to an older collector, which rejects the scrape keys at startup. | `bool` | `true` | no |
| <a name="input_secret_env"></a> [secret\_env](#input\_secret\_env) | A map of secrets to mount as environment variables from Google Secrets Manager (e.g. secret\_key=secret\_name). A value may pin a version as secret\_name@version; unpinned values mount latest, which breaks whenever a stray newer version exists — pin when the consumer must match a specific rotation (e.g. a SQL user's password). | `map(string)` | `{}` | no |
| <a name="input_service_account"></a> [service\_account](#input\_service\_account) | The email address of the service account to run the service as, and to invoke the job as. | `string` | n/a | yes |
| <a name="input_success_alert_alignment_period_seconds"></a> [success\_alert\_alignment\_period\_seconds](#input\_success\_alert\_alignment\_period\_seconds) | Alignment period for successful completion alert. 0 (default) to not create alert. | `number` | `0` | no |
| <a name="input_success_alert_documentation"></a> [success\_alert\_documentation](#input\_success\_alert\_documentation) | Markdown documentation attached to the success-absence alert. Shown in the incident and notification (e.g. a runbook or a Logs Explorer link). Empty (default) attaches none. | `string` | `""` | no |
| <a name="input_success_alert_duration_seconds"></a> [success\_alert\_duration\_seconds](#input\_success\_alert\_duration\_seconds) | How long the absence of successful executions must persist before the alert fires. If not set or 0, defaults to success\_alert\_alignment\_period\_seconds for backward compatibility. This is the 'trigger absence time' in GCP monitoring terms. | `number` | `0` | no |
| <a name="input_task_count"></a> [task\_count](#input\_task\_count) | The number of tasks to run. | `number` | `1` | no |
| <a name="input_team"></a> [team](#input\_team) | Team label to apply to resources (replaces deprecated 'squad'). | `string` | n/a | yes |
| <a name="input_timeout"></a> [timeout](#input\_timeout) | The maximum amount of time to allow the job to run, as a duration in seconds with an "s" suffix (e.g. "600s"). | `string` | `"600s"` | no |
| <a name="input_volume_mounts"></a> [volume\_mounts](#input\_volume\_mounts) | The volume mounts to mount the volumes to the container in the job. | <pre>list(object({<br/>    name       = string<br/>    mount_path = string<br/>  }))</pre> | `[]` | no |
| <a name="input_volumes"></a> [volumes](#input\_volumes) | The volumes to make available to the container in the job for mounting. | <pre>list(object({<br/>    name = string<br/>    empty_dir = optional(object({<br/>      medium     = optional(string, "MEMORY")<br/>      size_limit = optional(string)<br/>    }))<br/>    secret = optional(object({<br/>      secret = string<br/>      items = list(object({<br/>        version = string<br/>        path    = string<br/>      }))<br/>    }))<br/>    nfs = optional(object({<br/>      server    = string<br/>      path      = string<br/>      read_only = optional(bool, true)<br/>    }))<br/>    gcs = optional(object({<br/>      bucket        = string<br/>      read_only     = optional(bool, true)<br/>      mount_options = optional(list(string), [])<br/>    }))<br/>  }))</pre> | `[]` | no |
| <a name="input_vpc_access"></a> [vpc\_access](#input\_vpc\_access) | The VPC to send egress to. For more information, visit https://cloud.google.com/run/docs/configuring/vpc-direct-vpc | <pre>object({<br/>    # Currently, only one network interface is supported. Leave empty when<br/>    # connector is set instead — Cloud Run accepts one or the other.<br/>    network_interfaces = optional(list(object({<br/>      network    = string<br/>      subnetwork = string<br/>      tags       = optional(list(string))<br/>    })), [])<br/>    # Optional Serverless VPC Access connector, as a fully qualified id<br/>    # (projects/<project>/locations/<region>/connectors/<name>), egressing<br/>    # through it instead of a per-job Direct VPC Egress network interface.<br/>    connector = optional(string)<br/>    # Egress is one of "PRIVATE_RANGES_ONLY", "ALL_TRAFFIC", or "ALL_PRIVATE_RANGES"<br/>    egress = string<br/>  })</pre> | `null` | no |
| <a name="input_working_dir"></a> [working\_dir](#input\_working\_dir) | The working directory that contains the importpath. | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_egress"></a> [egress](#output\_egress) | The job's VPC egress setting, read from the planned job; null when the job has no VPC access. |
| <a name="output_id"></a> [id](#output\_id) | n/a |
| <a name="output_invocation_grants"></a> [invocation\_grants](#output\_invocation\_grants) | Job invocation bindings managed by this module, keyed by region. Excludes inherited and out-of-band IAM grants. |
| <a name="output_name"></a> [name](#output\_name) | n/a |
| <a name="output_network_tags"></a> [network\_tags](#output\_network\_tags) | Network tags on the job's direct VPC egress interface, read from the planned job; null when it is untagged or uses a connector. |
| <a name="output_product_env"></a> [product\_env](#output\_product\_env) | Rendered CHAINGUARD\_PRODUCT values from the job containers, keyed by region. |
| <a name="output_tag_bindings"></a> [tag\_bindings](#output\_tag\_bindings) | Cloud Run tag binding parents, values and locations, keyed by region/tag key. |
<!-- END_TF_DOCS -->

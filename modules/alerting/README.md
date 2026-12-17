<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9 |
| <a name="requirement_google"></a> [google](#requirement\_google) | >= 8.7.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | >= 8.7.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_logging_metric.cloud-run-failed-req](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.cloud-run-scaling-failure](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.cloudrun_timeout](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.dockerhub_ratelimit](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.github_ratelimit](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.r2_same_ratelimit](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_logging_metric.violation_metric](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/logging_metric) | resource |
| [google_monitoring_alert_policy.bad-rollout](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.cloud-run-failed-req](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.cloud-run-scaling-failure](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.fatal](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.grpc_error_rate](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.grpc_service_failure_rate](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.http_error_rate](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.nonzero-exitcode-job](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.nonzero-exitcode-svc](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.oom](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.panic](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.panic-stacktrace](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.pinned](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.pubsub_dead_letter_queue_messages](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.service_503_failure_rate_non_eventing](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.service_failure_rate_eventing](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.service_failure_rate_non_eventing](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.signal](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.workqueue_high_retry](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_dlq_alert_duration"></a> [dlq\_alert\_duration](#input\_dlq\_alert\_duration) | How long the dead-letter queue message count must stay above the threshold before the alert fires (e.g. '0s', '600s'). | `string` | `"0s"` | no |
| <a name="input_dlq_alert_threshold"></a> [dlq\_alert\_threshold](#input\_dlq\_alert\_threshold) | Number of dead-letter queue messages above which the alert fires. | `number` | `1` | no |
| <a name="input_dlq_filter"></a> [dlq\_filter](#input\_dlq\_filter) | additional filter to apply to dlq alert policy | `string` | `""` | no |
| <a name="input_enable_high_retry"></a> [enable\_high\_retry](#input\_enable\_high\_retry) | Whether to enable the workqueue high retry alert | `bool` | `false` | no |
| <a name="input_enable_scaling_alerts"></a> [enable\_scaling\_alerts](#input\_enable\_scaling\_alerts) | Whether to create the scaling and failed-request alert policies, which fire<br/>  when logs appear with<br/>    "The request was aborted because there was no available instance." or<br/>    "The request failed because either the HTTP response was malformed or connection to the instance had an error."<br/>  When false the policies are not created at all: a disabled policy still counts<br/>  against the project's alert policy quota. | `bool` | `false` | no |
| <a name="input_exclude_service_name_regex"></a> [exclude\_service\_name\_regex](#input\_exclude\_service\_name\_regex) | RE2 regex of Cloud Run service and job names that every alert leaves out, matched like service\_name\_regex. Pair it with another instance whose service\_name\_regex is the same value and whose name differs, so those alerts move rather than disappear. | `string` | `""` | no |
| <a name="input_exitcode_filter"></a> [exitcode\_filter](#input\_exitcode\_filter) | additional filter to apply to exitcode alert policy | `string` | `""` | no |
| <a name="input_failed_req_filter"></a> [failed\_req\_filter](#input\_failed\_req\_filter) | additional filter to apply to failed request alert policy | `string` | `""` | no |
| <a name="input_failure_rate_duration"></a> [failure\_rate\_duration](#input\_failure\_rate\_duration) | duration for condition to be active before alerting | `number` | `120` | no |
| <a name="input_failure_rate_exclude_services"></a> [failure\_rate\_exclude\_services](#input\_failure\_rate\_exclude\_services) | List of service names to exclude from the 5xx failure rate alert | `list(string)` | `[]` | no |
| <a name="input_failure_rate_ratio_threshold"></a> [failure\_rate\_ratio\_threshold](#input\_failure\_rate\_ratio\_threshold) | ratio threshold to alert for cloud run server failure rate. | `number` | `0.2` | no |
| <a name="input_global_only_alerts"></a> [global\_only\_alerts](#input\_global\_only\_alerts) | only enable global alerts. when true, only create alerts that are global. | `bool` | `false` | no |
| <a name="input_grpc_error_threshold"></a> [grpc\_error\_threshold](#input\_grpc\_error\_threshold) | threshold for grpc error. | `number` | `0.25` | no |
| <a name="input_grpc_failure_rate_exclude_services"></a> [grpc\_failure\_rate\_exclude\_services](#input\_grpc\_failure\_rate\_exclude\_services) | List of service names to exclude from non-grpc failure rate alert | `list(string)` | `[]` | no |
| <a name="input_grpc_non_error_codes"></a> [grpc\_non\_error\_codes](#input\_grpc\_non\_error\_codes) | List of grpc codes to not counted as error, case-sensitive. | `list(string)` | <pre>[<br/>  "OK",<br/>  "Aborted",<br/>  "AlreadyExists",<br/>  "Canceled",<br/>  "NotFound"<br/>]</pre> | no |
| <a name="input_http_error_documentation"></a> [http\_error\_documentation](#input\_http\_error\_documentation) | Markdown appended to the http error rate alert's documentation, below the summary line the module writes. Use it to say what the alert means for the team's services and how to troubleshoot it, with links to logs, dashboards or runbooks. | `string` | `""` | no |
| <a name="input_http_error_exclude_services"></a> [http\_error\_exclude\_services](#input\_http\_error\_exclude\_services) | List of service names to exclude from the http error rate alert. | `list(string)` | `[]` | no |
| <a name="input_http_error_method_status_exclusions"></a> [http\_error\_method\_status\_exclusions](#input\_http\_error\_method\_status\_exclusions) | Map of service names to method/status exclusions. Each entry excludes the service from the main http error condition and generates replacement conditions that exclude the specified method+code combination(s). Set `method` for a single HTTP method or `methods` for several, and `code` for a single status code or `codes` for several; exactly one of each pair must be set. | <pre>map(object({<br/>    method  = optional(string)<br/>    methods = optional(list(string), [])<br/>    code    = optional(string)<br/>    codes   = optional(list(string), [])<br/>  }))</pre> | `{}` | no |
| <a name="input_http_error_threshold"></a> [http\_error\_threshold](#input\_http\_error\_threshold) | threshold for http error. | `number` | `0.25` | no |
| <a name="input_job_exitcode_documentation"></a> [job\_exitcode\_documentation](#input\_job\_exitcode\_documentation) | Markdown appended to the Cloud Run job failure alert's documentation, below the summary line the module writes. Use it to say what a failed job means for the team and how to troubleshoot it, with links written in the text: the policy's links block does not reach Slack. Keep the rendered alert text under 3000 characters: Slack replaces the whole text of a longer alert with a notice that it was omitted, though the validation allows 8000. Link a runbook for longer steps. | `string` | `""` | no |
| <a name="input_job_exitcode_filter"></a> [job\_exitcode\_filter](#input\_job\_exitcode\_filter) | additional filter to apply to job exitcode alert policy | `string` | `""` | no |
| <a name="input_name"></a> [name](#input\_name) | Suffix of the alert display names, the X in "OOM Alert X". Defaults to team, or to global when team is empty. Set it when two instances share a team, such as a product carved out of its team's alerts with service\_name\_regex, so their policies can be told apart. | `string` | `""` | no |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | List of notification channels to alert. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_email"></a> [notification\_channels\_email](#input\_notification\_channels\_email) | Email notification channel. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_pager"></a> [notification\_channels\_pager](#input\_notification\_channels\_pager) | Incident.io notification channel. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_pubsub"></a> [notification\_channels\_pubsub](#input\_notification\_channels\_pubsub) | Pubsub notification channel. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_slack"></a> [notification\_channels\_slack](#input\_notification\_channels\_slack) | Slack notification channel. | `list(string)` | `[]` | no |
| <a name="input_oom_documentation"></a> [oom\_documentation](#input\_oom\_documentation) | Markdown appended to the OOM alert's documentation, below the summary line the module writes. Use it to say what the alert means for the team's services and how to troubleshoot it, with links to logs, dashboards or runbooks. | `string` | `""` | no |
| <a name="input_oom_filter"></a> [oom\_filter](#input\_oom\_filter) | additional filter to apply to oom alert policy | `string` | `""` | no |
| <a name="input_panic_documentation"></a> [panic\_documentation](#input\_panic\_documentation) | Markdown appended to the panic log entry alert's documentation, below the summary line the module writes. Use it to say what the alert means for the team's services and how to troubleshoot it, with links to logs, dashboards or runbooks. | `string` | `""` | no |
| <a name="input_panic_filter"></a> [panic\_filter](#input\_panic\_filter) | additional filter to apply to panic alert policy | `string` | `""` | no |
| <a name="input_product"></a> [product](#input\_product) | Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan. | `string` | `null` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_scaling_issue_filter"></a> [scaling\_issue\_filter](#input\_scaling\_issue\_filter) | additional filter to apply to scaling issue alert policy | `string` | `""` | no |
| <a name="input_service_name_regex"></a> [service\_name\_regex](#input\_service\_name\_regex) | RE2 regex of Cloud Run service and job names. When set, every alert covers only the services and jobs whose whole name matches it; the dead-letter alert matches it against the topic name before -dlq-, which is the trigger or workqueue name. Pair it with exclude\_service\_name\_regex on the team's own instance to send a product's alerts to different channels than the rest of the team's. | `string` | `""` | no |
| <a name="input_signal_documentation"></a> [signal\_documentation](#input\_signal\_documentation) | Markdown appended to the signal alert's documentation, below the summary line the module writes. Use it to say what the alert means for the team's services and how to troubleshoot it, with links to logs, dashboards or runbooks. | `string` | `""` | no |
| <a name="input_signal_filter"></a> [signal\_filter](#input\_signal\_filter) | additional filter to apply to signal alert policy | `string` | `""` | no |
| <a name="input_team"></a> [team](#input\_team) | Team label to apply to resources (replaces deprecated 'squad'). | `string` | n/a | yes |
| <a name="input_timeout_filter"></a> [timeout\_filter](#input\_timeout\_filter) | Unused: the module creates no timeout alert policy. Kept so callers that set it still plan. | `string` | `""` | no |

## Outputs

No outputs.
<!-- END_TF_DOCS -->

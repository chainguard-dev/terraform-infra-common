# `service-health`

This module sends Google Cloud incidents that affect a project to Slack, email,
Pub/Sub, or any other Cloud Monitoring notification channel, using
[Personalized Service Health](https://docs.cloud.google.com/service-health/docs/overview).

Unlike the public [status.cloud.google.com](https://status.cloud.google.com)
feed, Personalized Service Health only reports incidents relevant to the
project. Each time an incident is created or updated it writes an `EventLog`
entry to Cloud Logging. This module enables `servicehealth.googleapis.com` and
creates a log-match alert policy on those entries.

Service Health is project-scoped: instantiate the module once per project you
want covered.

```hcl
# Slack notification channels cannot be created through Terraform
# (https://github.com/hashicorp/terraform-provider-google/issues/11346),
# so create them in the console and look them up.
data "google_monitoring_notification_channel" "statuspage" {
  display_name = "Slack Statuspage"
}

module "service-health" {
  source = "chainguard-dev/common/infra//modules/service-health"

  project_id = var.project_id
  name       = "prod.example.com"

  notification_channels_slack = [
    data.google_monitoring_notification_channel.statuspage.name,
  ]
  notification_channels_email  = [google_monitoring_notification_channel.oncall_email.name]
  notification_channels_pubsub = [google_monitoring_notification_channel.incidents_pubsub.name]

  # Optional: only alert on what this environment runs.
  products  = ["Cloud Run", "Google Kubernetes Engine", "Cloud SQL"]
  locations = ["us-central1", "global"]
}
```

Service Health only logs updates made after the API is enabled. An incident
that was already open at rollout first shows up with state `CLOSED`, when its
final update lands. Incidents that start later are logged on `ACTIVE` and on
each update.

The policy extracts labels such as the incident's title and state from each
logged update, and each combination of extracted label values is its own Cloud
Monitoring alert
(https://cloud.google.com/logging/docs/alerting/monitoring-logs):

- An update whose label values match no open alert opens an alert, or re-opens
  a closed one with the same values, and sends a notification. A second
  incident, or an update that changes any extracted label, can therefore
  notify even while an earlier alert's `notification_rate_limit` period is
  running.
- An update that matches an open alert sends a notification only once
  `notification_rate_limit` has elapsed since that alert's last notification.
  An update inside that period sends nothing.
- An alert closes once `auto_close` passes with no matching update, or after
  7 days when `auto_close` is null or `""`, independent of the incident's
  state. Slack's "Alert open" status refers to that alert, not to the Google
  incident.

Cloud Monitoring also limits a log-based policy to 20 notifications and 20 new
alerts per day, and 2 new alerts per minute
(https://cloud.google.com/monitoring/quotas).

<!-- BEGIN_TF_DOCS -->
## Requirements

No requirements.

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | n/a |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [google_monitoring_alert_policy.incident](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_project_service.servicehealth](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_auto_close"></a> [auto\_close](#input\_auto\_close) | How long a Cloud Monitoring alert opened by the policy stays open without a matching log entry before it closes, independent of the incident's state, from 1800s (30 minutes) to 604800s (7 days). Set it to null or "" to omit it, and Cloud Monitoring closes the alert after 7 days. A matching update after the alert closes opens a new alert or re-opens the closed one, and can notify, even within notification\_rate\_limit. | `string` | `"1800s"` | no |
| <a name="input_enable_api"></a> [enable\_api](#input\_enable\_api) | Whether to enable servicehealth.googleapis.com in the project. Set to false if the API is enabled elsewhere. | `bool` | `true` | no |
| <a name="input_locations"></a> [locations](#input\_locations) | Only alert on incidents impacting at least one of these locations, matched as a substring of the event's impacted locations (e.g. "us-central1", "global"). Empty alerts on every location. | `list(string)` | `[]` | no |
| <a name="input_name"></a> [name](#input\_name) | Optional environment name (e.g. prod.example.com) prefixed to the notification subject, so several environments can share a channel. | `string` | `""` | no |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | Any other notification channels (e.g. webhook, PagerDuty, incident.io), as projects/<project>/notificationChannels/<id>. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_email"></a> [notification\_channels\_email](#input\_notification\_channels\_email) | Email notification channels to notify, as projects/<project>/notificationChannels/<id>. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_pubsub"></a> [notification\_channels\_pubsub](#input\_notification\_channels\_pubsub) | Pub/Sub notification channels to notify, as projects/<project>/notificationChannels/<id>. Useful for routing incidents to a custom formatter or another system. | `list(string)` | `[]` | no |
| <a name="input_notification_channels_slack"></a> [notification\_channels\_slack](#input\_notification\_channels\_slack) | Slack notification channels to notify, as projects/<project>/notificationChannels/<id>. Slack channels cannot be created through Terraform, so create them in the console and look them up with the google\_monitoring\_notification\_channel data source. | `list(string)` | `[]` | no |
| <a name="input_notification_rate_limit"></a> [notification\_rate\_limit](#input\_notification\_rate\_limit) | Minimum time between notifications for an open alert. The policy extracts labels from each Service Health log entry, and each combination of extracted label values is its own alert with its own limit, so an update that changes any extracted label, such as the incident's state, can notify sooner. Cloud Monitoring also caps a log-based policy at 20 notifications per day. | `string` | `"300s"` | no |
| <a name="input_products"></a> [products](#input\_products) | Only alert on incidents impacting at least one of these products, matched as a substring of the event's impacted products (e.g. "Cloud Run", "Google Kubernetes Engine"). Empty alerts on every product. | `list(string)` | `[]` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | The GCP project whose Personalized Service Health events are alerted on. Service Health is project-scoped: only incidents relevant to this project are reported. | `string` | n/a | yes |
| <a name="input_severity"></a> [severity](#input\_severity) | Severity of the alert policy: CRITICAL, ERROR, or WARNING. | `string` | `"WARNING"` | no |
| <a name="input_team"></a> [team](#input\_team) | Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan. | `string` | `null` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_alert_policy_name"></a> [alert\_policy\_name](#output\_alert\_policy\_name) | The resource name of the Service Health alert policy (projects/<project>/alertPolicies/<id>). |
| <a name="output_filter"></a> [filter](#output\_filter) | The Cloud Logging filter matched by the alert policy, for reuse in log views or sinks. |
<!-- END_TF_DOCS -->

# `cloudevent-trigger`

```mermaid
flowchart LR
    subgraph "regional network"
    A[[Pub/Sub topic]] -- notifies --> B(Cloud Run Service)
    end
```

This module abstracts regionalizied event-triggered services.
It's intended to be used with the "Broker" abstraction is described by the sibling [`cloudevent-broker`](./../cloudevent-broker/) module.

The intended usage of this module for consuming events is something like this:

```hcl
// Create a network with several regional subnets
module "networking" {
  source = "chainguard-dev/common/infra//modules/networking"

  name       = "my-networking"
  project_id = var.project_id
  regions    = [...]
}

// Create the Broker abstraction.
module "cloudevent-broker" {
  source = "chainguard-dev/common/infra//modules/cloudevent-broker"

  name       = "my-broker"
  project_id = var.project_id
  regions    = module.networking.regional-networks
}

module "bar-service" {
  source = "chainguard-dev/common/infra//modules/regional-go-service"

  project_id = var.project_id
  name       = "bar"
  regions    = module.networking.regional-networks

  service_account = google_service_account.bar.email
  containers = {
    "foo" = {
      source = {
        working_dir = path.module
        importpath  = "./cmd/foo"
      }
      ports = [{ container_port = 8080 }]
    }
  }
}

// Set up regionalized triggers to deliver filtered events from our regionalized
// brokers to our regionalized consumer services.
module "cloudevent-trigger" {
  for_each = module.networking.regional-networks

  source = "chainguard-dev/common/infra//modules/cloudevent-trigger"

  name       = "bar"
  project_id = var.project_id
  broker     = module.cloudevent-broker.broker[each.key]

  // Only trigger on bar-type events.
  filter     = { "type" : "dev.chainguard.bar" }

  // Only trigger on events with subject matching "foo/*"
  filter_prefix = { "subject": "foo/" }

  private-service = {
    region = each.key
    name   = module.bar-service.names[each.key]
  }
}
```

## Upgrade note: `team` and `product` labels

The module's topics, subscriptions, and bucket no longer carry `product` labels, and only the dead-letter topic carries `squad` and the transitional `team`; those services support [Resource Manager tags](https://docs.cloud.google.com/resource-manager/docs/tags/tags-supported-services), so attribute them with tags (`resource_manager_tags`) instead. The dead-letter topic carries a `squad` label and a transitional `team` label. The `alerting` module's per-team dead-letter alert matches on `team`, so `team` stays until that alert switches to `squad`. `product` is still accepted so existing callers keep planning, but it has no effect. On the first apply after upgrading, Terraform removes the other labels in place.

<!-- BEGIN_TF_DOCS -->
## Requirements

No requirements.

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_google"></a> [google](#provider\_google) | n/a |
| <a name="provider_google-beta"></a> [google-beta](#provider\_google-beta) | n/a |
| <a name="provider_random"></a> [random](#provider\_random) | n/a |

## Modules

| Name | Source | Version |
| ---- | ------ | ------- |
| <a name="module_authorize-delivery"></a> [authorize-delivery](#module\_authorize-delivery) | ../authorize-private-service | n/a |
| <a name="module_sa-name"></a> [sa-name](#module\_sa-name) | ../limited-concat | n/a |

## Resources

| Name | Type |
| ---- | ---- |
| [google-beta_google_project_service_identity.pubsub](https://registry.terraform.io/providers/hashicorp/google-beta/latest/docs/resources/google_project_service_identity) | resource |
| [google_monitoring_alert_policy.dead-letter](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_pubsub_subscription.dead-letter-pull-sub](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription) | resource |
| [google_pubsub_subscription.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription) | resource |
| [google_pubsub_subscription_iam_binding.allow-pubsub-to-ack](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_subscription_iam_binding) | resource |
| [google_pubsub_topic.dead-letter](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic) | resource |
| [google_pubsub_topic_iam_binding.allow-pubsub-to-send-to-dead-letter](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic_iam_binding) | resource |
| [google_service_account.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account) | resource |
| [google_service_account_iam_binding.allow-pubsub-to-mint-tokens](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/service_account_iam_binding) | resource |
| [google_storage_bucket.dlq_bucket](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket) | resource |
| [google_storage_bucket_iam_binding.binding_dlq_bucket_creator](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_binding) | resource |
| [google_storage_bucket_iam_binding.binding_dlq_bucket_reader](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket_iam_binding) | resource |
| [google_tags_location_tag_binding.dlq_bucket](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_location_tag_binding) | resource |
| [google_tags_tag_binding.dead_letter_subscription](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [google_tags_tag_binding.dead_letter_topic](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [google_tags_tag_binding.subscription](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [random_string.suffix](https://registry.terraform.io/providers/hashicorp/random/latest/docs/resources/string) | resource |
| [google_project.resource_manager_tags](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/project) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_ack_deadline_seconds"></a> [ack\_deadline\_seconds](#input\_ack\_deadline\_seconds) | The deadline for acking a message. | `number` | `300` | no |
| <a name="input_alert_on_dead_letter"></a> [alert\_on\_dead\_letter](#input\_alert\_on\_dead\_letter) | Alert (via notification\_channels) when events are dead-lettered. Dead-lettered events have exhausted their delivery attempts and will not be redelivered, so without this alert they are a silent failure mode. | `bool` | `false` | no |
| <a name="input_broker"></a> [broker](#input\_broker) | The name of the pubsub topic we are using as a broker. | `string` | n/a | yes |
| <a name="input_dead_letter_alert_documentation"></a> [dead\_letter\_alert\_documentation](#input\_dead\_letter\_alert\_documentation) | Markdown documentation attached to the dead-letter alert (e.g. what to check and a Logs Explorer link). Empty (default) attaches none. | `string` | `""` | no |
| <a name="input_dead_letter_retention"></a> [dead\_letter\_retention](#input\_dead\_letter\_retention) | How long the dead-letter subscription keeps an event that nothing has pulled, as a duration in seconds such as "604800s". Dead-lettered events are only replayable within this window. | `string` | `"86400s"` | no |
| <a name="input_enable_dlq_bucket"></a> [enable\_dlq\_bucket](#input\_enable\_dlq\_bucket) | Enable the messages to sink in the bucket for the dead letter. | `bool` | `false` | no |
| <a name="input_enable_message_ordering"></a> [enable\_message\_ordering](#input\_enable\_message\_ordering) | Whether to deliver messages that share an ordering key in the order they<br/>were published.<br/><br/>Note: Pub/Sub does not allow this setting to change on an existing<br/>subscription, so flipping it replaces the subscription. | `bool` | `false` | no |
| <a name="input_filter"></a> [filter](#input\_filter) | A Knative Trigger-style filter over the cloud event attributes.<br/><br/>This is normally used to filter relevant event types, for example:<br/><br/>  { "type" : "dev.chainguard.foo" }<br/><br/>In this case, only events with a type attribute of "dev.chainguard.foo" will be delivered. | `map(string)` | `{}` | no |
| <a name="input_filter_has_attributes"></a> [filter\_has\_attributes](#input\_filter\_has\_attributes) | A Knative Trigger-style filter over the cloud event attribute prefixes.<br/><br/>This can be used to filter on the presence of an event attribute, for example:<br/><br/>  ["location"]<br/><br/>In this case, any event with a type attribute of "location" will be delivered. | `list(string)` | `[]` | no |
| <a name="input_filter_not"></a> [filter\_not](#input\_filter\_not) | A Knative Trigger-style negative-equality filter over the cloud event<br/>attributes. Each entry generates a `NOT attributes.ce-<key>="<value>"`<br/>clause, AND-composed with the other filter elements.<br/><br/>Use a list (not a map) so the same key can appear multiple times — e.g.<br/>to skip events from several authors:<br/><br/>  filter\_not = [<br/>    { key = "authorid", value = "user-uuid-1" },<br/>    { key = "authorid", value = "user-uuid-2" },<br/>  ] | <pre>list(object({<br/>    key   = string<br/>    value = string<br/>  }))</pre> | `[]` | no |
| <a name="input_filter_not_has_attributes"></a> [filter\_not\_has\_attributes](#input\_filter\_not\_has\_attributes) | A Knative Trigger-style filter over the cloud event attribute prefixes.<br/><br/>This can be used to filter on the absence of an event attribute, for example:<br/><br/>  ["location"]<br/><br/>In this case, any event with a type attribute of "location" will NOT be delivered. | `list(string)` | `[]` | no |
| <a name="input_filter_prefix"></a> [filter\_prefix](#input\_filter\_prefix) | A Knative Trigger-style filter over the cloud event attribute prefixes.<br/><br/>This can be used to filter relevant event types, for example:<br/><br/>  { "type" : "dev.chainguard." }<br/><br/>In this case, any event with a type attribute that starts with "dev.chainguard." will be delivered. | `map(string)` | `{}` | no |
| <a name="input_gcs_region"></a> [gcs\_region](#input\_gcs\_region) | The region in which the GCS Bucket will be created if enabling dead letter queue to send messages to the GCS bucket. | `string` | `"US"` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels to apply to the trigger resources. | `map(string)` | `{}` | no |
| <a name="input_max_delivery_attempts"></a> [max\_delivery\_attempts](#input\_max\_delivery\_attempts) | The maximum number of delivery attempts for any event. | `number` | `20` | no |
| <a name="input_maximum_backoff"></a> [maximum\_backoff](#input\_maximum\_backoff) | The maximum delay between consecutive deliveries of a given message. | `number` | `600` | no |
| <a name="input_minimum_backoff"></a> [minimum\_backoff](#input\_minimum\_backoff) | The minimum delay between consecutive deliveries of a given message. | `number` | `10` | no |
| <a name="input_name"></a> [name](#input\_name) | n/a | `string` | n/a | yes |
| <a name="input_notification_channels"></a> [notification\_channels](#input\_notification\_channels) | List of notification channels to alert. | `list(string)` | n/a | yes |
| <a name="input_private-service"></a> [private-service](#input\_private-service) | The private cloud run service that is subscribing to these events. | <pre>object({<br/>    name   = string<br/>    region = string<br/>  })</pre> | n/a | yes |
| <a name="input_product"></a> [product](#input\_product) | Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan. | `string` | `null` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_project_number"></a> [project\_number](#input\_project\_number) | Optional project number of project\_id, used to build tag binding parents. When<br/>set, the module does not read the google\_project data source. Pass it when a<br/>caller uses a module-level depends\_on, which would otherwise defer the data<br/>source to apply and force every tag binding to be replaced. Must be known at<br/>plan time (for example the number of an existing project read from a<br/>`google_project` data source with no `depends_on`); leave it unset when the<br/>project is created in the same apply. | `string` | `null` | no |
| <a name="input_raw_filter"></a> [raw\_filter](#input\_raw\_filter) | Raw PubSub filter to apply, ignores other variables. https://cloud.google.com/pubsub/docs/subscription-message-filter#filtering_syntax | `string` | `""` | no |
| <a name="input_resource_manager_tags"></a> [resource\_manager\_tags](#input\_resource\_manager\_tags) | Resource Manager tags to bind to this module's taggable resources, as tagKeys/<id> => tagValues/<id>. | `map(string)` | `{}` | no |
| <a name="input_team"></a> [team](#input\_team) | Sets the squad label and the transitional team label on the dead-letter topic. The alerting module's per-team DLQ alert matches on team, so team stays until that alert switches to squad. Cost attribution comes from Resource Manager tags, not labels. | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_dead-letter-broker"></a> [dead-letter-broker](#output\_dead-letter-broker) | The name of the dead-letter topic, which is used to store events that could not be delivered. |
| <a name="output_dead-letter-gcs-bucket"></a> [dead-letter-gcs-bucket](#output\_dead-letter-gcs-bucket) | The name of the dead-letter GCS bucket, which is used to store events that could not be delivered. |
| <a name="output_dead-letter-retention"></a> [dead-letter-retention](#output\_dead-letter-retention) | How long the dead-letter subscription keeps an event that nothing has pulled. Dead-lettered events are only replayable within this window. |
| <a name="output_dead_letter_alert"></a> [dead\_letter\_alert](#output\_dead\_letter\_alert) | The dead-letter alert policy's display name and documentation, or null when alert\_on\_dead\_letter is false. |
| <a name="output_service_account_email"></a> [service\_account\_email](#output\_service\_account\_email) | The email of the delivery service account. Each push to the private service carries an OIDC token for it, so a broker ingress receiving this trigger's pushes records it as the events' ce-actor. |
| <a name="output_tag_binding_parents"></a> [tag\_binding\_parents](#output\_tag\_binding\_parents) | The parent of every Pub/Sub tag binding, keyed by binding and tag key. |
<!-- END_TF_DOCS -->

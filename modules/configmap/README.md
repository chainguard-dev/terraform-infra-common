# `configmap`

This module encapsulates the creation of a Google Secret Manager secret to hold
a piece of data in a manner that can be used as an environment variable or
volume with Cloud Run. As the expectation is that this data is not sensitive it
takes it directly to populate the secret.

```hcl
module "my-configmap" {
  source = "chainguard-dev/common/infra//modules/configmap"

  project_id = var.project_id
  name       = "my-configmap"

  # What the service accessing this configuration will run as.
  service-account = google_service_account.foo.email

  # The raw data of the configuration.
  data = <<EOT
  This is the data that will go into
  the "configmap".
  EOT

  # Optionally: channels to notify if this configuration is manipulated.
  notification-channels = [ ... ]
}

module "foo-service" {
  source     = "chainguard-dev/common/infra//modules/regional-go-service"
  project_id = var.project_id
  name       = "foo"
  regions    = module.networking.regional-networks

  service_account = google_service_account.foo.email
  containers = {
    "foo" = {
      source = {
        working_dir = path.module
        importpath  = "./cmd/foo"
      }
      ports = [{ container_port = 8080 }]
      volume_mounts = [{
        name       = "foo"
        mount_path = "/var/run/foo/"
      }]
    }
  }
  volumes = [{
    name = "foo"
    secret = {
      secret = module.my-configmap.secret_id
      items = [{
        version = module.my-configmap.version
        path    = "my-filename"
      }]
    }
  }]
}
```

## Write-only payload

The version is written through `secret_data_wo`, with `secret_data_wo_version`
set to the SHA-256 of `data`. The provider reads a version's payload on
refresh unless it was written that way, so Terraform plans need only
`roles/secretmanager.viewer`, not `secretAccessor`, and the payload stays out
of state. Changing `data` still adds a new version.

### Runbook: upgrading from a release that used `secret_data`

Both `secret_data` and `secret_data_wo_version` force replacement, and the
provider can't import a version as write-only, so the first plan after the
upgrade replaces `google_secret_manager_secret_version.data` in every
instance: `-/+ must be replaced`, one to add and one to destroy per instance.

1. Plan. The replaced version's `deletion_policy` is `ABANDON`, so the
   "destroy" only forgets the old version; it stays enabled in Secret Manager.
   The new version holds the same bytes. Expect nothing else to change, except
   resources that pin `module.NAME.version` (Cloud Run services and jobs,
   rolling to a new revision with identical config).
2. Apply. Each secret gains one version, which becomes `latest`.
3. Verify, without reading payloads:

   ```shell
   gcloud secrets versions list SECRET --project PROJECT --limit 2
   gcloud secrets versions describe latest --secret SECRET --project PROJECT
   ```

   `latest` is the new version and the previous one is still `enabled`. Cloud
   Run revisions that pin the version are ready:
   `gcloud run services describe SERVICE --region REGION --format='value(status.conditions)'`.
4. Later plans show no change to the version.
5. Only then remove `secretAccessor` from the stage's plan identity. Until
   every configmap instance in the stage has applied this release, its state
   still holds a `secret_data` version, and refreshing that version calls
   `AccessSecretVersion`. The provider logs a denied read and keeps the value
   from state rather than failing the plan, but the call is still made.

Rollback: pin the module to its previous release. Its plan replaces the
version again with a `secret_data` copy of the same data, which is safe for
the same reason. A reader that must stay on the old version can pin its
number; the old version stays enabled until someone disables it.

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
| [google_secret_manager_secret.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/secret_manager_secret) | resource |
| [google_secret_manager_secret_iam_binding.authorize-access](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/secret_manager_secret_iam_binding) | resource |
| [google_secret_manager_secret_version.data](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/secret_manager_secret_version) | resource |
| [google_tags_tag_binding.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/tags_tag_binding) | resource |
| [google_client_openid_userinfo.me](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/client_openid_userinfo) | data source |
| [google_project.project](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/project) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_data"></a> [data](#input\_data) | The data to place in the secret. | `string` | n/a | yes |
| <a name="input_labels"></a> [labels](#input\_labels) | Labels to apply to the secret. | `map(string)` | `{}` | no |
| <a name="input_name"></a> [name](#input\_name) | The name to give the secret. | `string` | n/a | yes |
| <a name="input_notification-channels"></a> [notification-channels](#input\_notification-channels) | The channels to notify if the configuration data is improperly accessed. | `list(string)` | n/a | yes |
| <a name="input_product"></a> [product](#input\_product) | Unused: cost attribution comes from Resource Manager tags, not labels. Kept so existing callers still plan. | `string` | `null` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | n/a | `string` | n/a | yes |
| <a name="input_project_number"></a> [project\_number](#input\_project\_number) | Optional project number of project\_id, used to build tag binding parents. When<br/>set, the module does not read the google\_project data source. Pass it when a<br/>caller uses a module-level depends\_on, which would otherwise defer the data<br/>source to apply and force every tag binding to be replaced. Must be known at<br/>plan time (for example the number of an existing project read from a<br/>`google_project` data source with no `depends_on`); leave it unset when the<br/>project is created in the same apply. | `string` | `null` | no |
| <a name="input_replication_locations"></a> [replication\_locations](#input\_replication\_locations) | List of GCP regions for user\_managed replication. When null (default), uses automatic replication. | `list(string)` | `null` | no |
| <a name="input_resource_manager_tags"></a> [resource\_manager\_tags](#input\_resource\_manager\_tags) | Resource Manager tags to bind to the backing secret, as tagKeys/<id> => tagValues/<id>. | `map(string)` | `{}` | no |
| <a name="input_service-account"></a> [service-account](#input\_service-account) | The email of the service account that will access the secret. | `string` | n/a | yes |
| <a name="input_team"></a> [team](#input\_team) | Team label to apply to resources (replaces deprecated 'squad'). | `string` | n/a | yes |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_access_binding_etag"></a> [access\_binding\_etag](#output\_access\_binding\_etag) | The etag of the IAM binding that lets the service account read the secret. Reference it to order a consumer after that access exists. |
| <a name="output_secret_id"></a> [secret\_id](#output\_secret\_id) | The ID of the secret. |
| <a name="output_secret_version_id"></a> [secret\_version\_id](#output\_secret\_version\_id) | The ID of the secret version. |
| <a name="output_version"></a> [version](#output\_version) | The secret version. |
<!-- END_TF_DOCS -->

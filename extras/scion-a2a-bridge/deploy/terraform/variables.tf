# Copyright 2026 Google LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

variable "project_id" {
  description = "GCP project ID where the scion-a2a-bridge Cloud Run service, Cloud SQL instance, and Secret Manager secrets are deployed."
  type        = string

  validation {
    condition     = length(trimspace(var.project_id)) > 0
    error_message = "project_id must be a non-empty GCP project ID."
  }
}

variable "region" {
  description = "GCP region for Cloud Run, Cloud SQL, and Serverless VPC Access."
  type        = string
  default     = "us-central1"
}

variable "service_name" {
  description = "Name of the Cloud Run v2 service and prefix for associated resources."
  type        = string
  default     = "scion-a2a-bridge"
}

variable "bridge_image_uri" {
  description = "Immutable container image URI with sha256 digest (e.g. REGION-docker.pkg.dev/PROJECT/REPO/scion-a2a-bridge@sha256:...)."
  type        = string

  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.bridge_image_uri))
    error_message = "bridge_image_uri must be pinned to an immutable @sha256:<64-hex-digest> digest."
  }
}

variable "external_url" {
  description = "Public HTTPS base URL where A2A clients reach the bridge (used for Agent Card URLs and GRPC_AUTH_AUDIENCE)."
  type        = string

  validation {
    condition     = can(regex("^https://", var.external_url))
    error_message = "external_url must start with https://."
  }
}

variable "hub_endpoint" {
  description = "HTTPS endpoint URL of the Scion Hub (e.g. https://hub.example.com)."
  type        = string

  validation {
    condition     = can(regex("^https://", var.hub_endpoint))
    error_message = "hub_endpoint must start with https://."
  }
}

variable "hub_admin_user" {
  description = "Hub admin user email used by the bridge for administrative Hub API operations."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.hub_admin_user))
    error_message = "hub_admin_user must be a valid email address."
  }
}

variable "hub_service_account_email" {
  description = "Service account email of the Scion Hub. Granted roles/run.invoker and listed in GRPC_AUTH_SUBJECTS for BrokerService control RPCs. Must be distinct from ge_invoker_service_account_email."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.iam\\.gserviceaccount\\.com$", var.hub_service_account_email))
    error_message = "hub_service_account_email must be a valid GCP service account email."
  }
}

variable "ge_invoker_service_account_email" {
  description = "Service account email used by Gemini Enterprise / Discovery Engine to invoke the Cloud Run endpoint via X-Serverless-Authorization. Granted roles/run.invoker ONLY (never listed in GRPC_AUTH_SUBJECTS)."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.iam\\.gserviceaccount\\.com$", var.ge_invoker_service_account_email))
    error_message = "ge_invoker_service_account_email must be a valid GCP service account email."
  }
}

variable "expected_audience" {
  description = "Expected Google OIDC ID token audience configured on the Scion Hub trusted issuer (server.federation.trusted_issuers for https://accounts.google.com)."
  type        = string

  validation {
    condition     = length(trimspace(var.expected_audience)) > 0
    error_message = "expected_audience must be non-empty for hubBearer OIDC verification."
  }
}

variable "provider_organization" {
  description = "Operator organization name advertised in A2A Agent Cards."
  type        = string
}

variable "provider_url" {
  description = "Operator organization URL advertised in A2A Agent Cards."
  type        = string

  validation {
    condition     = can(regex("^https://", var.provider_url))
    error_message = "provider_url must start with https://."
  }
}

variable "exposed_projects" {
  description = "List of Scion projects exposed through the A2A bridge."
  type = list(object({
    slug             = string
    default_template = optional(string, "default")
    auto_provision   = optional(bool, false)
    exposed_agents   = optional(list(string), [])
  }))

  validation {
    condition     = length(var.exposed_projects) > 0
    error_message = "At least one project must be configured in exposed_projects."
  }
}

variable "uat_cache_ttl" {
  description = "TTL for Hub /api/v1/auth/me introspection cache under hubBearer (max 300s)."
  type        = string
  default     = "60s"
}

variable "min_instance_count" {
  description = "Minimum Cloud Run replica count (>= 2 recommended for HA lease handover)."
  type        = number
  default     = 2

  validation {
    condition     = var.min_instance_count >= 1
    error_message = "min_instance_count must be at least 1 (2+ recommended for HA)."
  }
}

variable "max_instance_count" {
  description = "Maximum Cloud Run replica count."
  type        = number
  default     = 10
}

variable "ingress" {
  description = "Cloud Run v2 ingress policy. Defaults to INGRESS_TRAFFIC_ALL with strict roles/run.invoker IAM bindings (never allUsers)."
  type        = string
  default     = "INGRESS_TRAFFIC_ALL"
}

variable "vpc_network" {
  description = "VPC network name or self-link used when creating a Serverless VPC Access connector."
  type        = string
  default     = "default"
}

variable "vpc_connector_id" {
  description = "Existing Serverless VPC Access connector resource ID. If empty and create_vpc_connector is true, a new connector is created."
  type        = string
  default     = ""
}

variable "create_vpc_connector" {
  description = "Whether to provision a Serverless VPC Access connector when vpc_connector_id is empty."
  type        = bool
  default     = true
}

variable "vpc_connector_cidr" {
  description = "RFC 1918 /28 CIDR range for the Serverless VPC Access connector (used when create_vpc_connector is true)."
  type        = string
  default     = "10.8.0.0/28"
}

variable "vpc_egress" {
  description = "VPC egress setting for Cloud Run v2 (PRIVATE_RANGES_ONLY or ALL_TRAFFIC)."
  type        = string
  default     = "PRIVATE_RANGES_ONLY"
}

variable "cloudsql_tier" {
  description = "Cloud SQL PostgreSQL 15 machine tier."
  type        = string
  default     = "db-custom-2-4096"
}

variable "cloudsql_availability_type" {
  description = "Cloud SQL availability type (REGIONAL for HA or ZONAL)."
  type        = string
  default     = "REGIONAL"
}

variable "cloudsql_deletion_protection" {
  description = "Whether to enable deletion protection on the Cloud SQL PostgreSQL instance."
  type        = bool
  default     = true
}

variable "cloudsql_db_name" {
  description = "PostgreSQL database name storing a2a_sdk_tasks CAS state and bridge metadata."
  type        = string
  default     = "scion_a2a_bridge"
}

variable "cloudsql_db_user" {
  description = "PostgreSQL database username for the A2A bridge."
  type        = string
  default     = "scion_a2a_bridge"
}

variable "hub_signing_key_secret_id" {
  description = "Secret Manager secret ID (within project_id) holding the Hub's base64-encoded HS256 signing key. The secret shell is created by Terraform; populate its secret version out-of-band."
  type        = string
  default     = "scion-hub-signing-key"
}

variable "labels" {
  description = "Common GCP resource labels applied across provisioned resources."
  type        = map(string)
  default = {
    app        = "scion-a2a-bridge"
    managed-by = "terraform"
  }
}

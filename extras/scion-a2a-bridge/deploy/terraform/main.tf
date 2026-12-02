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

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.30.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.6.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

locals {
  vpc_connector_id = (
    var.vpc_connector_id != ""
    ? var.vpc_connector_id
    : (var.create_vpc_connector ? google_vpc_access_connector.bridge[0].id : null)
  )

  hub_signing_key_secret_resource = "projects/${var.project_id}/secrets/${google_secret_manager_secret.hub_signing_key.secret_id}"

  # Unix-socket Cloud SQL PostgreSQL DSN used by standalone mode (a2a_sdk_tasks CAS state).
  cloudsql_database_url = format(
    "postgres://%s:%s@/%s?host=/cloudsql/%s&sslmode=disable",
    var.cloudsql_db_user,
    urlencode(random_password.db_password.result),
    var.cloudsql_db_name,
    google_sql_database_instance.bridge_pg.connection_name,
  )

  rendered_bridge_config = templatefile("${path.module}/scion-a2a-bridge.hubbearer.yaml.tmpl", {
    external_url                = var.external_url
    provider_organization       = var.provider_organization
    provider_url                = var.provider_url
    hub_endpoint                = var.hub_endpoint
    hub_admin_user              = var.hub_admin_user
    signing_key_secret_resource = local.hub_signing_key_secret_resource
    expected_audience           = var.expected_audience
    uat_cache_ttl               = var.uat_cache_ttl
    exposed_projects            = var.exposed_projects
  })
}

# ---------------------------------------------------------------------------
# Principal separation precondition (docs/deployment.md)
# ---------------------------------------------------------------------------
check "distinct_hub_and_ge_invoker_principals" {
  assert {
    condition     = lower(trimspace(var.hub_service_account_email)) != lower(trimspace(var.ge_invoker_service_account_email))
    error_message = "ge_invoker_service_account_email must be distinct from hub_service_account_email so GE cannot invoke gRPC BrokerService control methods."
  }
}

# ---------------------------------------------------------------------------
# Dedicated Cloud Run runtime service account
# ---------------------------------------------------------------------------
resource "google_service_account" "bridge_runtime" {
  account_id   = "${var.service_name}-rt"
  display_name = "Scion A2A Bridge Cloud Run runtime service account"
  project      = var.project_id
}

resource "google_project_iam_member" "bridge_runtime_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

resource "google_project_iam_member" "bridge_runtime_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

resource "google_project_iam_member" "bridge_runtime_metric_writer" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

# ---------------------------------------------------------------------------
# Serverless VPC Access connector (optional if an existing connector is passed)
# ---------------------------------------------------------------------------
resource "google_vpc_access_connector" "bridge" {
  count         = var.vpc_connector_id == "" && var.create_vpc_connector ? 1 : 0
  name          = "${var.service_name}-vpc"
  project       = var.project_id
  region        = var.region
  network       = var.vpc_network
  ip_cidr_range = var.vpc_connector_cidr
}

# ---------------------------------------------------------------------------
# Cloud SQL PostgreSQL 15 instance & database for a2a_sdk_tasks CAS state
# ---------------------------------------------------------------------------
resource "random_id" "pg_suffix" {
  byte_length = 4
}

resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

resource "google_sql_database_instance" "bridge_pg" {
  name                = "${var.service_name}-pg-${random_id.pg_suffix.hex}"
  project             = var.project_id
  region              = var.region
  database_version    = "POSTGRES_15"
  deletion_protection = var.cloudsql_deletion_protection

  settings {
    tier              = var.cloudsql_tier
    availability_type = var.cloudsql_availability_type
    disk_autoresize   = true

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = var.cloudsql_availability_type == "REGIONAL"
    }

    ip_configuration {
      ipv4_enabled = false
      ssl_mode     = "ENCRYPTED_ONLY"
    }

    user_labels = var.labels
  }
}

resource "google_sql_database" "bridge_db" {
  name     = var.cloudsql_db_name
  project  = var.project_id
  instance = google_sql_database_instance.bridge_pg.name
}

resource "google_sql_user" "bridge_user" {
  name     = var.cloudsql_db_user
  project  = var.project_id
  instance = google_sql_database_instance.bridge_pg.name
  password = random_password.db_password.result
}

# ---------------------------------------------------------------------------
# Secret Manager secrets + runtime SA IAM bindings
# ---------------------------------------------------------------------------

# Hub HS256 signing key secret (populate version out-of-band so key material
# never enters Terraform state).
resource "google_secret_manager_secret" "hub_signing_key" {
  secret_id = var.hub_signing_key_secret_id
  project   = var.project_id
  labels    = var.labels

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_iam_member" "bridge_runtime_signing_key" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.hub_signing_key.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

# PostgreSQL DATABASE_URL secret for standalone mode (a2a_sdk_tasks CAS store).
resource "google_secret_manager_secret" "database_url" {
  secret_id = "${var.service_name}-database-url"
  project   = var.project_id
  labels    = var.labels

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "database_url" {
  secret      = google_secret_manager_secret.database_url.id
  secret_data = local.cloudsql_database_url
}

resource "google_secret_manager_secret_iam_member" "bridge_runtime_database_url" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.database_url.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

# Rendered scion-a2a-bridge.yaml mounted at /etc/scion-a2a-bridge/config.yaml.
resource "google_secret_manager_secret" "bridge_config" {
  secret_id = "${var.service_name}-config"
  project   = var.project_id
  labels    = var.labels

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "bridge_config" {
  secret      = google_secret_manager_secret.bridge_config.id
  secret_data = local.rendered_bridge_config
}

resource "google_secret_manager_secret_iam_member" "bridge_runtime_bridge_config" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.bridge_config.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.bridge_runtime.email}"
}

# ---------------------------------------------------------------------------
# Cloud Run v2 service (HA multi-instance, h2c port muxing, dual-header auth)
# ---------------------------------------------------------------------------
resource "google_cloud_run_v2_service" "bridge" {
  name     = var.service_name
  location = var.region
  project  = var.project_id
  ingress  = var.ingress
  labels   = var.labels

  template {
    service_account                  = google_service_account.bridge_runtime.email
    execution_environment            = "EXECUTION_ENVIRONMENT_GEN2"
    max_instance_request_concurrency = 80
    timeout                          = "300s"

    scaling {
      min_instance_count = var.min_instance_count
      max_instance_count = var.max_instance_count
    }

    dynamic "vpc_access" {
      for_each = local.vpc_connector_id != null ? [1] : []
      content {
        connector = local.vpc_connector_id
        egress    = var.vpc_egress
      }
    }

    volumes {
      name = "cloudsql"
      cloud_sql_instance {
        instances = [google_sql_database_instance.bridge_pg.connection_name]
      }
    }

    volumes {
      name = "bridge-config"
      secret {
        secret = google_secret_manager_secret.bridge_config.secret_id
        items {
          version = google_secret_manager_secret_version.bridge_config.version
          path    = "config.yaml"
        }
      }
    }

    containers {
      image = var.bridge_image_uri
      args  = ["--standalone", "--config", "/etc/scion-a2a-bridge/config.yaml"]

      # h2c enables HTTP/2 cleartext transport behind Cloud Run TLS termination,
      # multiplexing gRPC BrokerService and A2A JSON-RPC/SSE on container port 8080.
      ports {
        name           = "h2c"
        container_port = 8080
      }

      env {
        name  = "A2A_STANDALONE"
        value = "true"
      }

      env {
        name  = "MUX_PORTS"
        value = "true"
      }

      env {
        name  = "SCION_LOG_GCP"
        value = "true"
      }

      env {
        name = "DATABASE_URL"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.database_url.secret_id
            version = "latest"
          }
        }
      }

      env {
        name  = "GRPC_AUTH_MODE"
        value = "google_id_token"
      }

      env {
        name  = "GRPC_AUTH_AUDIENCE"
        value = var.external_url
      }

      env {
        # Only the Scion Hub service account is authorized for gRPC control RPCs.
        name  = "GRPC_AUTH_SUBJECTS"
        value = var.hub_service_account_email
      }

      env {
        # Distinct Gemini Enterprise / Discovery Engine invoker SA (cannot call gRPC control).
        name  = "GE_INVOKER_SERVICE_ACCOUNT"
        value = var.ge_invoker_service_account_email
      }

      resources {
        limits = {
          cpu    = "1000m"
          memory = "512Mi"
        }
        cpu_idle = false
      }

      volume_mounts {
        name       = "cloudsql"
        mount_path = "/cloudsql"
      }

      volume_mounts {
        name       = "bridge-config"
        mount_path = "/etc/scion-a2a-bridge"
      }

      startup_probe {
        http_get {
          path = "/healthz"
          port = 8080
        }
        initial_delay_seconds = 2
        period_seconds        = 5
        failure_threshold     = 3
      }

      liveness_probe {
        http_get {
          path = "/healthz"
          port = 8080
        }
        period_seconds    = 10
        failure_threshold = 3
      }
    }
  }

  depends_on = [
    google_project_iam_member.bridge_runtime_cloudsql_client,
    google_secret_manager_secret_iam_member.bridge_runtime_signing_key,
    google_secret_manager_secret_iam_member.bridge_runtime_database_url,
    google_secret_manager_secret_iam_member.bridge_runtime_bridge_config,
    google_secret_manager_secret_version.database_url,
    google_secret_manager_secret_version.bridge_config,
  ]
}

# ---------------------------------------------------------------------------
# Cloud Run Invoker IAM (strict principal-only; never allUsers)
# ---------------------------------------------------------------------------

# Gemini Enterprise / Discovery Engine invoker SA (X-Serverless-Authorization).
resource "google_cloud_run_v2_service_iam_member" "ge_invoker" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.bridge.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${var.ge_invoker_service_account_email}"
}

# Scion Hub service account for BrokerService gRPC control plane.
resource "google_cloud_run_v2_service_iam_member" "hub_invoker" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.bridge.name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${var.hub_service_account_email}"
}

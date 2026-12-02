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

output "service_url" {
  description = "HTTPS URL of the deployed scion-a2a-bridge Cloud Run v2 service."
  value       = google_cloud_run_v2_service.bridge.uri
}

output "agent_card_discovery_url" {
  description = "Root A2A Agent Card discovery URL (/.well-known/agent-card.json) for the bridge."
  value       = "${google_cloud_run_v2_service.bridge.uri}/.well-known/agent-card.json"
}

output "runtime_service_account_email" {
  description = "Dedicated Cloud Run runtime service account email."
  value       = google_service_account.bridge_runtime.email
}

output "cloudsql_connection_name" {
  description = "Cloud SQL PostgreSQL 15 instance connection name (used for a2a_sdk_tasks CAS state)."
  value       = google_sql_database_instance.bridge_pg.connection_name
}

output "hub_signing_key_secret_id" {
  description = "Secret Manager resource ID where the Hub HS256 base64 signing key version must be populated."
  value       = google_secret_manager_secret.hub_signing_key.id
}

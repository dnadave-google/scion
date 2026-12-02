# Scion A2A Bridge — Cloud Run v2 Terraform Module

This Terraform module deploys `scion-a2a-bridge` in high-availability (HA) standalone mode on Google Cloud Run v2 with:

- **Cloud Run v2 service** (`h2c` single-port multiplexing on container port `8080`, `min_instance_count >= 2`, Gen2 execution environment, `/healthz` startup and liveness probes).
- **Cloud SQL PostgreSQL 15** (`a2a_sdk_tasks` CAS task store and lease state, private-IP / Cloud SQL Auth socket, automated backups).
- **Secret Manager + least-privilege IAM** for `hub.signing_key_secret`, `DATABASE_URL`, and the rendered `scion-a2a-bridge.yaml` config (`auth.scheme: hubBearer`).
- **Serverless VPC Access connector** (`PRIVATE_RANGES_ONLY` egress by default).
- **Dedicated runtime service account** (`<service_name>-rt`) and strict **principal-separated `roles/run.invoker` bindings**:
  - `hub_service_account_email` — granted `roles/run.invoker` **and** listed in `GRPC_AUTH_SUBJECTS` for gRPC `BrokerService` control RPCs.
  - `ge_invoker_service_account_email` — granted `roles/run.invoker` **only** (for Gemini Enterprise / Discovery Engine `X-Serverless-Authorization`) and **never** listed in `GRPC_AUTH_SUBJECTS`.

## Prerequisites

1. Build and push the `scion-a2a-bridge` container image to Artifact Registry and resolve its immutable `@sha256:...` digest:
   ```bash
   gcloud artifacts docker images describe "${IMAGE_URI}:${TAG}" \
     --format='value(image_summary.digest)'
   ```
2. Configure the Scion Hub to trust Google OIDC credentials (`server.federation.trusted_issuers`):
   ```yaml
   server:
     federation:
       trusted_issuers:
         - issuer_url: "https://accounts.google.com"
           issuer_type: "user"
           expected_audience: "<YOUR_EXPECTED_AUDIENCE>"
   ```
3. Ensure the required GCP APIs are enabled in your target project:
   - `run.googleapis.com`
   - `sqladmin.googleapis.com`
   - `secretmanager.googleapis.com`
   - `vpcaccess.googleapis.com`
   - `discoveryengine.googleapis.com` (for Gemini Enterprise registration)

## Deployment

1. Create a `terraform.tfvars` file (do **not** commit real project IDs or credentials):
   ```hcl
   project_id                       = "<YOUR_GCP_PROJECT_ID>"
   region                           = "us-central1"
   bridge_image_uri                 = "<REGION>-docker.pkg.dev/<PROJECT>/<REPO>/scion-a2a-bridge@sha256:<64-HEX-DIGEST>"
   external_url                     = "https://a2a.example.com"
   hub_endpoint                     = "https://hub.example.com"
   hub_admin_user                   = "a2a-bridge@example.com"
   hub_service_account_email        = "scion-hub@<HUB_PROJECT>.iam.gserviceaccount.com"
   ge_invoker_service_account_email = "ge-invoker@<GE_PROJECT>.iam.gserviceaccount.com"
   expected_audience                = "<YOUR_GOOGLE_OIDC_EXPECTED_AUDIENCE>"
   provider_organization            = "Your Organization"
   provider_url                     = "https://example.com"

   exposed_projects = [
     {
       slug             = "my-project"
       default_template = "default"
       auto_provision   = false
       exposed_agents   = []
     }
   ]
   ```

2. Initialize and apply the Terraform configuration:
   ```bash
   terraform init
   terraform plan -out=tfplan
   terraform apply tfplan
   ```

3. Populate the Hub HS256 base64 signing key secret version out-of-band (never stored in Terraform state):
   ```bash
   gcloud secrets versions add "$(terraform output -raw hub_signing_key_secret_id | awk -F/ '{print $NF}')" \
     --project="<YOUR_GCP_PROJECT_ID>" \
     --data-file=/path/to/hub-signing-key.b64
   ```

## Registering with Gemini Enterprise (Discovery Engine)

Use the parameterized registration script to fetch the live A2A Agent Card and register it with Discovery Engine:

```bash
./register_discovery_engine_agent.sh \
  --project-id "<YOUR_GCP_PROJECT_ID>" \
  --location "global" \
  --engine-id "<YOUR_DISCOVERY_ENGINE_ID>" \
  --agent-card-url "$(terraform output -raw agent_card_discovery_url)" \
  --display-name "Scion Agent" \
  --description "Scion A2A Bridge"
```

Pass `--dry-run` first to inspect the resolved Agent Card and Discovery Engine request payload without mutating state.

## Verification

1. **Health check** (using an identity token with `roles/run.invoker`):
   ```bash
   SERVICE_URL="$(terraform output -raw service_url)"
   curl -fsS -H "X-Serverless-Authorization: Bearer $(gcloud auth print-identity-token)" \
     "${SERVICE_URL}/healthz"
   ```
2. **Agent Card discovery**:
   ```bash
   curl -fsS -H "X-Serverless-Authorization: Bearer $(gcloud auth print-identity-token)" \
     "$(terraform output -raw agent_card_discovery_url)" | python3 -m json.tool
   ```
3. **Principal separation check**: Confirm that `ge_invoker_service_account_email` can invoke HTTPS A2A endpoints with `X-Serverless-Authorization` + a valid user `Authorization: Bearer <OIDC_TOKEN>`, while gRPC `BrokerService` control methods reject the GE invoker SA with `PERMISSION_DENIED`.

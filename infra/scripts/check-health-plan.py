#!/usr/bin/env python3
"""Check a private Terraform plan without printing credentials or payloads."""
import json
import sys

PROJECT = "robur-505508"
NUMBER = "112122569407"
ALLOWED = {
    "google_project_service", "google_sql_database_instance", "google_sql_database", "google_sql_user",
    "random_password", "google_secret_manager_secret", "google_secret_manager_secret_version",
    "google_service_account", "google_project_iam_member", "google_storage_bucket",
    "google_storage_bucket_iam_member", "google_artifact_registry_repository_iam_member",
    "google_secret_manager_secret_iam_member", "google_cloud_run_v2_service", "google_cloud_scheduler_job", "google_cloud_run_v2_job_iam_member",
    "google_cloud_run_v2_service_iam_member", "google_cloud_run_v2_job", "google_billing_budget",
    "google_monitoring_alert_policy", "google_project_iam_custom_role",
    "google_compute_global_address", "google_compute_region_network_endpoint_group", "google_compute_backend_service",
    "google_compute_ssl_policy", "google_compute_url_map", "google_compute_managed_ssl_certificate", "google_compute_target_https_proxy", "google_compute_global_forwarding_rule",
}

def check(plan):
    errors = []
    sql_instances = 0
    for resource in plan.get("resource_changes", []):
        if resource.get("mode") == "data":
            continue
        kind, address = resource["type"], resource["address"]
        change = resource["change"]
        after = change.get("after") or {}
        if kind not in ALLOWED:
            errors.append(f"{address}: resource type outside the Cloud Run beta")
        if "delete" in change["actions"]:
            errors.append(f"{address}: deletion/replacement requires separate review")
        if after.get("project") is not None and str(after["project"]) not in {PROJECT, NUMBER}:
            errors.append(f"{address}: project must be {PROJECT}")
        if kind == "google_secret_manager_secret_version" and not any(
                str(after.get("secret", "")).startswith(f"projects/{project}/secrets/robur-health-") for project in [PROJECT, NUMBER]):
            errors.append(f"{address}: secret must belong to Robur")
        if kind == "google_sql_database_instance":
            sql_instances += 1
            settings = after.get("settings", [{}])[0]
            if (after.get("region") != "europe-west2" or settings.get("tier") != "db-f1-micro"
                    or settings.get("disk_size") != 10 or settings.get("disk_autoresize") is not False
                    or settings.get("availability_type") != "ZONAL"):
                errors.append(f"{address}: database exceeds the approved beta envelope")
        if kind == "google_cloud_run_v2_service":
            template = after.get("template", [{}])[0]
            scaling = template.get("scaling", [{}])[0]
            limits = template.get("containers", [{}])[0].get("resources", [{}])[0].get("limits", {})
            identity = after.get("name") == "robur-identity" and address == "google_cloud_run_v2_service.identity"
            if identity:
                containers = template.get("containers", [])
                proxy = next((c for c in containers if c.get("name") == "cloudsql"), {})
                proxy_limits = proxy.get("resources", [{}])[0].get("limits", {})
                if (len(containers) != 2 or proxy.get("image") != "gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.18.2"
                        or proxy_limits != {"cpu": "0.1", "memory": "128Mi"}):
                    errors.append(f"{address}: identity proxy exceeds its bounded envelope")
            if (scaling.get("min_instance_count", 0) != 0 or scaling.get("max_instance_count") != 1
                    or limits.get("cpu") != "1" or limits.get("memory") != ("1Gi" if identity else "512Mi")):
                errors.append(f"{address}: service exceeds the approved beta envelope")
        if kind.startswith("google_compute_"):
            if not after.get("name", "").startswith("robur-app-"):
                errors.append(f"{address}: only the approved Robur HTTPS frontend is permitted")
            if kind == "google_compute_managed_ssl_certificate" and after.get("managed", [{}])[0].get("domains") != ["app.robur.fit"]:
                errors.append(f"{address}: unexpected certificate domain")
            if kind == "google_compute_global_forwarding_rule" and after.get("port_range") not in {"443", "443-443"}:
                errors.append(f"{address}: HTTPS frontend must expose port 443 only")
        if kind == "google_cloud_scheduler_job" and (after.get("name") != "robur-health-briefing" or after.get("schedule") != "*/15 * * * *" or after.get("region") != "europe-west2"):
            errors.append(f"{address}: unexpected scheduled compute")
        if kind == "google_billing_budget":
            filters = after.get("budget_filter", [{}])[0]
            amount = after.get("amount", [{}])[0].get("specified_amount", [{}])[0]
            cap = {"USD": 50, "SEK": 400}.get(amount.get("currency_code"), 0)
            if filters.get("projects") != [f"projects/{NUMBER}"] or not 0 < int(amount.get("units", 0)) <= cap:
                errors.append(f"{address}: budget scope or alert amount changed")
    if sql_instances > 1:
        errors.append("Only one Cloud SQL instance is approved; identity uses its isolated database.")
    return errors

if __name__ == "__main__":
    with open(sys.argv[1]) as source:
        errors = check(json.load(source))
    if errors:
        raise SystemExit("\n".join(errors))
    print("Plan verified: Robur only, no deletions, approved Cloud Run/PostgreSQL capacity.")

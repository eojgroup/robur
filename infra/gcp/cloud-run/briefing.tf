variable "enable_briefing" {
  type    = bool
  default = false
}
variable "briefing_smtp_json" {
  type      = string
  sensitive = true
  default   = ""
}
resource "google_service_account" "briefing" {
  project      = var.project_id
  account_id   = "robur-briefing-runtime"
  display_name = "Robur daily briefing delivery"
}
resource "google_project_iam_member" "briefing_sql" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.briefing.email}"
}
resource "google_secret_manager_secret" "briefing" {
  project   = var.project_id
  secret_id = "robur-health-briefing-smtp"
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
  depends_on = [google_project_service.required["secretmanager.googleapis.com"]]
}
resource "google_secret_manager_secret_version" "briefing" {
  count       = var.enable_briefing ? 1 : 0
  secret      = "projects/${data.google_project.current.number}/secrets/${google_secret_manager_secret.briefing.secret_id}"
  secret_data = var.briefing_smtp_json
}
resource "google_secret_manager_secret_iam_member" "briefing" {
  for_each  = { smtp = google_secret_manager_secret.briefing.secret_id, database = google_secret_manager_secret.database_urls["runtime"].secret_id }
  project   = var.project_id
  secret_id = each.value
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.briefing.email}"
}
resource "google_cloud_run_v2_job" "briefing" {
  count               = var.enable_briefing ? 1 : 0
  project             = var.project_id
  location            = var.region
  name                = "robur-health-briefing"
  deletion_protection = true
  template {
    parallelism = 1
    task_count  = 1
    template {
      service_account = google_service_account.briefing.email
      max_retries     = 0
      timeout         = "300s"
      containers {
        image   = var.container_image
        command = ["node", "apps/api/dist/briefing-worker.js"]
        env {
          name  = "BRIEFING_DELIVERY_ENABLED"
          value = "false"
        }
        resources { limits = { cpu = "1", memory = "512Mi" } }
        env {
          name = "DATABASE_URL"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.database_urls["runtime"].secret_id
              version = google_secret_manager_secret_version.runtime.version
            }
          }
        }
        env {
          name = "SMTP_CONFIG"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.briefing.secret_id
              version = google_secret_manager_secret_version.briefing[0].version
            }
          }
        }
        volume_mounts {
          name       = "cloudsql"
          mount_path = "/cloudsql"
        }
      }
      volumes {
        name = "cloudsql"
        cloud_sql_instance { instances = [google_sql_database_instance.health.connection_name] }
      }
    }
  }
  depends_on = [google_project_iam_member.briefing_sql, google_secret_manager_secret_iam_member.briefing, google_cloud_run_v2_job.migrate]
}
resource "google_service_account" "briefing_trigger" {
  project      = var.project_id
  account_id   = "robur-briefing-trigger"
  display_name = "Invoke only the Robur briefing job"
}
resource "google_cloud_run_v2_job_iam_member" "briefing_trigger" {
  count    = var.enable_briefing ? 1 : 0
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_job.briefing[0].name
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.briefing_trigger.email}"
}
resource "google_cloud_scheduler_job" "briefing" {
  count       = var.enable_briefing ? 1 : 0
  project     = var.project_id
  region      = var.region
  name        = "robur-health-briefing"
  description = "Deliver opted-in briefings at 08:00 in each account timezone"
  schedule    = "*/15 * * * *"
  time_zone   = "UTC"
  paused      = true
  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/${google_cloud_run_v2_job.briefing[0].id}:run"
    oauth_token {
      service_account_email = google_service_account.briefing_trigger.email
    }
  }
  depends_on = [google_project_service.required["cloudscheduler.googleapis.com"], google_cloud_run_v2_job_iam_member.briefing_trigger]
}

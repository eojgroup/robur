locals {
  identity_url      = "https://robur-identity-${data.google_project.current.number}.${var.region}.run.app"
  identity_database = "robur_identity"
  identity_role     = "robur_identity"
}
variable "identity_container_image" {
  description = "Pinned Robur Keycloak image, built from the reviewed image and Apple extension."
  type        = string
  default     = "europe-west2-docker.pkg.dev/robur-505508/robur-app/robur-identity:bootstrap"
}
resource "random_password" "identity" {
  for_each = toset(["db-password", "bootstrap", "provisioner"])
  length   = 40
  special  = false
}
resource "google_sql_database" "identity" {
  project  = var.project_id
  instance = google_sql_database_instance.health.name
  name     = local.identity_database
}
resource "google_sql_user" "identity" {
  project  = var.project_id
  instance = google_sql_database_instance.health.name
  name     = local.identity_role
  password = random_password.identity["db-password"].result
}
resource "google_secret_manager_secret" "identity" {
  for_each  = toset(["db-password", "bootstrap", "provisioner", "admin-db-url"])
  project   = var.project_id
  secret_id = "robur-health-identity-${each.key}"
  replication {
    user_managed {
      replicas { location = var.region }
    }
  }
}
resource "google_secret_manager_secret_version" "identity" {
  for_each    = google_secret_manager_secret.identity
  secret      = "projects/${data.google_project.current.number}/secrets/${each.value.secret_id}"
  secret_data = each.key == "admin-db-url" ? "postgresql://postgres:${random_password.migrations.result}@localhost/${local.identity_database}?host=${urlencode("/cloudsql/${google_sql_database_instance.health.connection_name}")}" : random_password.identity[each.key].result
  depends_on  = [google_sql_database.identity, google_sql_user.identity]
}
resource "google_service_account" "identity" {
  project      = var.project_id
  account_id   = "robur-identity-runtime"
  display_name = "Robur dedicated identity service"
}
resource "google_project_iam_member" "identity_sql" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.identity.email}"
}
resource "google_secret_manager_secret_iam_member" "identity_runtime" {
  for_each  = toset(["db-password", "bootstrap"])
  project   = var.project_id
  secret_id = google_secret_manager_secret.identity[each.key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.identity.email}"
}
resource "google_secret_manager_secret_iam_member" "identity_migration" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.identity["admin-db-url"].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.migrations.email}"
}
resource "google_cloud_run_v2_service" "identity" {
  project             = var.project_id
  location            = var.region
  name                = "robur-identity"
  deletion_protection = true
  ingress             = "INGRESS_TRAFFIC_ALL"
  template {
    service_account                  = google_service_account.identity.email
    execution_environment            = "EXECUTION_ENVIRONMENT_GEN2"
    timeout                          = "120s"
    max_instance_request_concurrency = 20
    scaling {
      min_instance_count = 0
      max_instance_count = 1
    }
    containers {
      name       = "keycloak"
      image      = var.identity_container_image
      args       = ["start", "--optimized", "--cache=local"]
      depends_on = ["cloudsql"]
      ports { container_port = 8080 }
      resources {
        limits            = { cpu = "1", memory = "1Gi" }
        cpu_idle          = true
        startup_cpu_boost = false
      }
      dynamic "env" {
        for_each = {
          KC_HOSTNAME                 = local.identity_url
          KC_HTTP_ENABLED             = "true"
          KC_PROXY_HEADERS            = "xforwarded"
          KC_DB_URL                   = "jdbc:postgresql://127.0.0.1:5432/${local.identity_database}"
          KC_DB_USERNAME              = local.identity_role
          KC_DB_POOL_INITIAL_SIZE     = "1"
          KC_DB_POOL_MIN_SIZE         = "0"
          KC_DB_POOL_MAX_SIZE         = "3"
          KC_BOOTSTRAP_ADMIN_USERNAME = "robur-bootstrap"
          JAVA_OPTS_KC_HEAP           = "-XX:MaxRAMPercentage=65 -XX:InitialRAMPercentage=30"
        }
        content {
          name  = env.key
          value = env.value
        }
      }
      dynamic "env" {
        for_each = { KC_DB_PASSWORD = "db-password", KC_BOOTSTRAP_ADMIN_PASSWORD = "bootstrap" }
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.identity[env.value].secret_id
              version = google_secret_manager_secret_version.identity[env.value].version
            }
          }
        }
      }
      startup_probe {
        period_seconds    = 5
        failure_threshold = 40
        http_get {
          path = "/health/ready"
          port = 9000
        }
      }
      liveness_probe {
        period_seconds = 30
        http_get {
          path = "/health/live"
          port = 9000
        }
      }
    }
    containers {
      name  = "cloudsql"
      image = "gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.18.2"
      args  = ["--structured-logs", "--address=0.0.0.0", "--port=5432", google_sql_database_instance.health.connection_name]
      resources {
        limits   = { cpu = "0.1", memory = "128Mi" }
        cpu_idle = true
      }
      startup_probe {
        period_seconds    = 2
        failure_threshold = 30
        tcp_socket { port = 5432 }
      }
    }
  }
  depends_on = [google_project_iam_member.identity_sql, google_secret_manager_secret_iam_member.identity_runtime,
  google_secret_manager_secret_version.identity]
}
resource "google_cloud_run_v2_service_iam_member" "identity_web" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.identity.name
  role     = "roles/run.invoker"
  member   = "allUsers"
}
output "identity_url" { value = local.identity_url }

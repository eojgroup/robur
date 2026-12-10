# Existing resources were provisioned with the authenticated CLI, then imported.
resource "google_compute_global_address" "app" {
  depends_on = [google_project_service.required["compute.googleapis.com"]]
  project    = var.project_id
  name       = "robur-app-ip"
}
resource "google_compute_region_network_endpoint_group" "app" {
  depends_on            = [google_project_service.required["compute.googleapis.com"]]
  project               = var.project_id
  name                  = "robur-app-neg"
  region                = var.region
  network_endpoint_type = "SERVERLESS"
  cloud_run { service = google_cloud_run_v2_service.health.name }
}
resource "google_compute_backend_service" "app" {
  project                         = var.project_id
  name                            = "robur-app-backend"
  load_balancing_scheme           = "EXTERNAL_MANAGED"
  protocol                        = "HTTP"
  connection_draining_timeout_sec = 0
  backend { group = google_compute_region_network_endpoint_group.app.id }
}
resource "google_compute_url_map" "app" {
  project         = var.project_id
  name            = "robur-app-map"
  default_service = google_compute_backend_service.app.id
}
resource "google_compute_managed_ssl_certificate" "app" {
  depends_on = [google_project_service.required["compute.googleapis.com"]]
  project    = var.project_id
  name       = "robur-app-cert"
  managed { domains = ["app.robur.fit"] }
}
resource "google_compute_target_https_proxy" "app" {
  project          = var.project_id
  name             = "robur-app-https"
  url_map          = google_compute_url_map.app.id
  ssl_policy       = google_compute_ssl_policy.app.id
  ssl_certificates = [google_compute_managed_ssl_certificate.app.id]
}
resource "google_compute_global_forwarding_rule" "app" {
  project               = var.project_id
  name                  = "robur-app-https"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_address            = google_compute_global_address.app.address
  target                = google_compute_target_https_proxy.app.id
  port_range            = "443"
}
output "app_ip" { value = google_compute_global_address.app.address }

resource "google_compute_ssl_policy" "app" {
  depends_on      = [google_project_service.required["compute.googleapis.com"]]
  project         = var.project_id
  name            = "robur-app-tls"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}

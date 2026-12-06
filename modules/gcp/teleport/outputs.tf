output "proxy_addr" {
  description = "The proxy's address as agents and tsh take it."
  value       = "${var.domain}:443"
}

output "cluster_name" {
  description = "The Teleport cluster's name."
  value       = var.domain
}

output "public_ip" {
  description = "The server's static IP. `domain`, and `*.domain` for application access, must resolve to it: Teleport can't get its certificate until they do."
  value       = google_compute_address.this.address
}

output "instance_name" {
  description = "The VM, for `gcloud compute ssh <name> --zone <zone> --tunnel-through-iap`."
  value       = google_compute_instance.this.name
}

output "zone" {
  description = "The VM's zone."
  value       = google_compute_instance.this.zone
}

output "service_account_email" {
  description = "The VM's service account."
  value       = google_service_account.this.email
}

output "sessions_bucket" {
  description = "Cloud Storage bucket holding session recordings."
  value       = google_storage_bucket.sessions.name
}

output "network_id" {
  description = "The server's VPC network."
  value       = google_compute_network.this.id
}

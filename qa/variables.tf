variable "db_username" { default = "postgres" }
variable "db_password" { default = "postgres123" }
variable "jwt_secret" {}
variable "google_client_id" {}
variable "google_client_secret" {}
variable "stripe_api_key" {}
variable "stripe_webhook_secret" {}
variable "stripe_success_url" {}
variable "stripe_cancel_url" {}
variable "stripe_price_per_hour" {}
variable "firebase_database_url" {}
variable "firebase_credentials_path" {}
variable "mail_host" {}
variable "mail_port" {}
variable "mail_username" {}
variable "mail_password" {}
variable "hivemq_broker_url" {}
variable "hivemq_username" {}
variable "hivemq_password" {}
variable "slot_duration_minutes" {}
variable "slot_generation_days_forward" {}

# Variables para Frontend (vite prefix)
variable "vite_firebase_api_key" { type = string }
variable "vite_firebase_auth_domain" { type = string }
variable "vite_firebase_project_id" { type = string }
variable "vite_firebase_storage_bucket" { type = string }
variable "vite_firebase_messaging_sender_id" { type = string }
variable "vite_firebase_app_id" { type = string }

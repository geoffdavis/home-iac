variable "aws_region" {
  description = "AWS region for resources"
  type        = string
  default     = "us-west-2"
}

variable "google_project_id" {
  description = "Google Cloud project holding the Home Assistant Google Calendar OAuth app (see google.tf)"
  type        = string
  default     = "praxis-flight-268017"
}

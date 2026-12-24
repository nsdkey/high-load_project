terraform {
  required_version = ">= 1.11, < 2.0"
  backend "s3" {}

  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "0.267.0"
    }
  }
}

provider "yandex" {
  folder_id = var.folder_id
  zone      = var.zones[0]
}

variable "folder_id" {
  type = string
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Use dev or prod."
  }
}

variable "zones" {
  type = list(string)
}

variable "nodes" {
  type = object({
    platform = string
    per_zone = number
    cores    = number
    memory   = number
    disk     = number
  })
}

variable "postgres" {
  type = object({
    preset      = string
    disk        = number
    backup_days = number
  })
}

variable "valkey" {
  type = object({
    preset = string
    disk   = number
  })
}

variable "media_bytes" {
  type = number
}

variable "postgres_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "valkey_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

locals {
  name         = "news-feed-${var.environment}"
  prod         = var.environment == "prod"
  stage        = local.prod ? "PRODUCTION" : "PRESTABLE"
  master_zones = local.prod ? ["ru-central1-a", "ru-central1-b", "ru-central1-d"] : var.zones
  k8s_version  = "1.34"
}

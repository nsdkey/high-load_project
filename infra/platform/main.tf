terraform {
  required_version = ">= 1.10, < 2.0"
  backend "s3" {}

  required_providers {
    helm = {
      source  = "hashicorp/helm"
      version = "3.0.2"
    }
  }
}

variable "environment" {
  type = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Use dev or prod."
  }
}

variable "kube_context" {
  type = string
}

variable "ingress_ip" {
  description = "Public ingress_ip output of the cloud configuration for this environment."
  type        = string
}

provider "helm" {
  kubernetes = {
    config_path    = pathexpand("~/.kube/config")
    config_context = var.kube_context
  }
}

locals {
  istio_repository = "https://blob.istio.io/istio-release/charts"
  istio_version    = "1.32.1"
  istiod_files = var.environment == "prod" ? [
    "istiod-values.yaml", "istiod-values-prod.yaml"
  ] : ["istiod-values.yaml"]
  gateway_files = var.environment == "prod" ? [
    "gateway-values.yaml", "gateway-values-prod.yaml"
  ] : ["gateway-values.yaml"]
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  repository       = local.istio_repository
  chart            = "base"
  version          = local.istio_version
  namespace        = "istio-system"
  create_namespace = true
}

resource "helm_release" "istiod" {
  name       = "istiod"
  repository = local.istio_repository
  chart      = "istiod"
  version    = local.istio_version
  namespace  = helm_release.istio_base.namespace
  values     = [for file_name in local.istiod_files : file("${path.module}/${file_name}")]
}

resource "helm_release" "istio_ingress" {
  name             = "istio-ingress"
  repository       = local.istio_repository
  chart            = "gateway"
  version          = local.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  timeout          = 900
  values           = [for file_name in local.gateway_files : file("${path.module}/${file_name}")]
  set = [{
    name  = "service.loadBalancerIP"
    value = var.ingress_ip
    type  = "string"
  }]

  depends_on = [helm_release.istiod]
}

resource "helm_release" "monitoring" {
  name             = "monitoring"
  repository       = "https://prometheus-community.github.io/helm-charts"
  chart            = "kube-prometheus-stack"
  version          = "93.5.0"
  namespace        = "monitoring"
  create_namespace = true
  values           = [file("${path.module}/monitoring-values-${var.environment}.yaml")]
}

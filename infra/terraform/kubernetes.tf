resource "yandex_iam_service_account" "master" {
  name = "${local.name}-master"
}

resource "yandex_iam_service_account" "nodes" {
  name = "${local.name}-nodes"
}

resource "yandex_resourcemanager_folder_iam_member" "master" {
  for_each  = toset(["k8s.clusters.agent", "vpc.publicAdmin", "load-balancer.admin"])
  folder_id = var.folder_id
  role      = each.key
  member    = "serviceAccount:${yandex_iam_service_account.master.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "nodes" {
  folder_id = var.folder_id
  role      = "container-registry.images.puller"
  member    = "serviceAccount:${yandex_iam_service_account.nodes.id}"
}

resource "yandex_kubernetes_cluster" "feed" {
  name                    = local.name
  network_id              = yandex_vpc_network.feed.id
  service_account_id      = yandex_iam_service_account.master.id
  node_service_account_id = yandex_iam_service_account.nodes.id
  cluster_ipv4_range      = "10.112.0.0/16"
  service_ipv4_range      = "10.96.0.0/16"

  master {
    version            = local.k8s_version
    public_ip          = false
    security_group_ids = [yandex_vpc_security_group.cluster.id]

    dynamic "zonal" {
      for_each = local.prod ? [] : var.zones
      content {
        zone      = zonal.value
        subnet_id = yandex_vpc_subnet.zone[zonal.value].id
      }
    }

    dynamic "regional" {
      for_each = local.prod ? [1] : []
      content {
        region = "ru-central1"
        dynamic "location" {
          for_each = yandex_vpc_subnet.zone
          content {
            zone      = location.key
            subnet_id = location.value.id
          }
        }
      }
    }
  }

  depends_on = [
    yandex_resourcemanager_folder_iam_member.master,
    yandex_resourcemanager_folder_iam_member.nodes
  ]
}

resource "yandex_kubernetes_node_group" "workers" {
  for_each   = toset(var.zones)
  cluster_id = yandex_kubernetes_cluster.feed.id
  name       = "${local.name}-${each.key}"
  version    = local.k8s_version

  instance_template {
    platform_id = var.nodes.platform
    resources {
      cores         = var.nodes.cores
      memory        = var.nodes.memory
      core_fraction = 100
    }
    boot_disk {
      type = "network-ssd"
      size = var.nodes.disk
    }
    network_interface {
      nat        = true
      subnet_ids = [yandex_vpc_subnet.zone[each.key].id]
      security_group_ids = [
        yandex_vpc_security_group.cluster.id,
        yandex_vpc_security_group.ingress.id
      ]
    }
  }

  scale_policy {
    fixed_scale {
      size = var.nodes.per_zone
    }
  }

  allocation_policy {
    location {
      zone = each.key
    }
  }
}

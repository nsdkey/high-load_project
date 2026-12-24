resource "yandex_vpc_network" "feed" {
  name = local.name
}

resource "yandex_vpc_subnet" "zone" {
  for_each       = toset(local.master_zones)
  name           = "${local.name}-${each.key}"
  network_id     = yandex_vpc_network.feed.id
  zone           = each.key
  v4_cidr_blocks = [cidrsubnet("10.10.0.0/16", 4, index(local.master_zones, each.key))]
}

resource "yandex_vpc_address" "ingress" {
  name = "${local.name}-ingress"
  external_ipv4_address {
    zone_id = var.zones[0]
  }
}

output "ingress_ip" {
  value = yandex_vpc_address.ingress.external_ipv4_address[0].address
}

resource "yandex_vpc_security_group" "cluster" {
  name       = "${local.name}-internal"
  network_id = yandex_vpc_network.feed.id

  ingress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
  }

  ingress {
    protocol       = "ANY"
    v4_cidr_blocks = ["10.10.0.0/16", "10.112.0.0/16", "10.96.0.0/16"]
  }

  ingress {
    protocol          = "TCP"
    predefined_target = "loadbalancer_healthchecks"
    from_port         = 0
    to_port           = 65535
  }

  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "ingress" {
  name       = "${local.name}-https"
  network_id = yandex_vpc_network.feed.id

  ingress {
    protocol       = "TCP"
    port           = 30443
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "data" {
  name       = "${local.name}-data"
  network_id = yandex_vpc_network.feed.id

  dynamic "ingress" {
    for_each = [6432, 6380]
    content {
      protocol       = "TCP"
      port           = ingress.value
      v4_cidr_blocks = ["10.10.0.0/16", "10.112.0.0/16"]
    }
  }

  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

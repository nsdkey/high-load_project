resource "yandex_mdb_postgresql_cluster" "feed" {
  name               = local.name
  environment        = local.stage
  network_id         = yandex_vpc_network.feed.id
  security_group_ids = [yandex_vpc_security_group.data.id]

  config {
    version = "16"
    resources {
      resource_preset_id = var.postgres.preset
      disk_type_id       = "network-ssd"
      disk_size          = var.postgres.disk
    }
    pooler_config {
      pooling_mode = "TRANSACTION"
    }
    backup_window_start {
      hours   = 1
      minutes = 0
    }
    backup_retain_period_days = var.postgres.backup_days
  }

  dynamic "host" {
    for_each = toset(local.master_zones)
    content {
      zone             = host.value
      subnet_id        = yandex_vpc_subnet.zone[host.value].id
      assign_public_ip = false
    }
  }
}

resource "yandex_mdb_postgresql_user" "feed" {
  cluster_id          = yandex_mdb_postgresql_cluster.feed.id
  name                = "feed"
  password_wo         = var.postgres_password
  password_wo_version = 1
  conn_limit          = local.prod ? 4096 : 50

  settings = {
    synchronous_commit = "on"
  }
}

resource "yandex_mdb_postgresql_database" "feed" {
  cluster_id = yandex_mdb_postgresql_cluster.feed.id
  name       = "feed"
  owner      = yandex_mdb_postgresql_user.feed.name
}

resource "yandex_mdb_redis_cluster" "feed" {
  name               = local.name
  environment        = local.stage
  network_id         = yandex_vpc_network.feed.id
  security_group_ids = [yandex_vpc_security_group.data.id]
  tls_enabled        = true
  sharded            = false

  config {
    version             = "8.0-valkey"
    password_wo         = var.valkey_password
    password_wo_version = 1
  }

  resources {
    resource_preset_id = var.valkey.preset
    disk_type_id       = "network-ssd"
    disk_size          = var.valkey.disk
  }

  dynamic "host" {
    for_each = toset(var.zones)
    content {
      zone      = host.value
      subnet_id = yandex_vpc_subnet.zone[host.value].id
    }
  }
}

resource "yandex_storage_bucket" "media" {
  folder_id             = var.folder_id
  bucket                = "${local.name}-media-${var.folder_id}"
  default_storage_class = "STANDARD"
  max_size              = var.media_bytes

  anonymous_access_flags {
    read        = false
    list        = false
    config_read = false
  }
}

output "storage" {
  value = {
    postgres = yandex_mdb_postgresql_cluster.feed.id
    valkey   = yandex_mdb_redis_cluster.feed.id
    media    = yandex_storage_bucket.media.bucket
  }
}

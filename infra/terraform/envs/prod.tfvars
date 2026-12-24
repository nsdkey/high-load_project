environment = "prod"
zones       = ["ru-central1-a", "ru-central1-d"]

nodes = {
  platform = "standard-v3"
  per_zone = 96
  cores    = 24
  memory   = 48
  disk     = 50
}

postgres = {
  preset      = "s3-c96-m576"
  disk        = 3072
  backup_days = 30
}

valkey = {
  preset = "hm3-c2-m8"
  disk   = 16
}

media_bytes = 40000000000000

environment = "dev"
zones       = ["ru-central1-a"]

nodes = {
  platform = "standard-v3"
  per_zone = 1
  cores    = 4
  memory   = 8
  disk     = 30
}

postgres = {
  preset      = "s3-c2-m8"
  disk        = 10
  backup_days = 7
}

valkey = {
  preset = "hm3-c2-m8"
  disk   = 16
}

media_bytes = 1000000000

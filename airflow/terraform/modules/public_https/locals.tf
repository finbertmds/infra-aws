locals {
  lab        = var.lab
  account_id = local.lab.lab_config.account_id
  region     = local.lab.lab_config.region
  name       = "${local.lab.lab_config.name}-https"

}


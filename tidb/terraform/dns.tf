# Private DNS name of every TiDB SQL node (role tidb). Callers use the name, so replacing an EC2 instance
# (new private IP) needs no change on their side: the record follows the instance
# in the same apply. The zone answers only inside associated VPCs: this VPC, plus
# the caller VPCs that the data-platform-network stack associates.

variable "private_dns_name" {
  description = "Private DNS name of every TiDB SQL node (role tidb), served by a Route 53 private hosted zone of this stack (about 0.50 USD/month, also while the lab is stopped). Null: no zone, callers use the private IP."
  type        = string
  default     = "tidb.data-platform.internal"

  validation {
    condition     = var.private_dns_name == null || can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.]){1,}[a-z]{2,63}$", var.private_dns_name))
    error_message = "private_dns_name must be a lowercase domain name such as tidb.data-platform.internal, or null."
  }
}

# The zone ignores changes of its VPC list (see below), so a new VPC must replace it.
resource "terraform_data" "dns_vpc" {
  count = var.private_dns_name == null ? 0 : 1

  input = aws_vpc.lab.id
}

resource "aws_route53_zone" "service" {
  count = var.private_dns_name == null ? 0 : 1

  name    = var.private_dns_name
  comment = "TiDB lab private name (managed by the tidb stack)"

  vpc {
    vpc_id = aws_vpc.lab.id
  }

  tags = {
    Name = "${local.name}-private-dns"
  }

  lifecycle {
    # Caller VPCs are associated by the data-platform-network stack.
    ignore_changes       = [vpc]
    replace_triggered_by = [terraform_data.dns_vpc]
  }
}

resource "aws_route53_record" "service" {
  count = var.private_dns_name == null ? 0 : 1

  zone_id = aws_route53_zone.service[0].zone_id
  name    = var.private_dns_name
  type    = "A"
  ttl     = 60
  records = local.tidb_role_hosts.tidb
}

output "private_dns_name" {
  description = "Private DNS name of TiDB (null when off)."
  value       = var.private_dns_name
}

output "private_dns_zone_id" {
  description = "Private hosted zone ID. Pass it to the data-platform-network stack as tidb.private_dns_zone_id."
  value       = one(aws_route53_zone.service[*].zone_id)
}

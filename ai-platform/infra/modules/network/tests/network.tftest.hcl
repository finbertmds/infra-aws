mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-southeast-2a", "ap-southeast-2b", "ap-southeast-2c"] }
  }
  mock_data "aws_region" {
    defaults = { region = "ap-southeast-2" }
  }
}

variables {
  name = "aip-test"
}

run "single_nat_two_azs" {
  command = plan
  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_subnet.app) == 2 && length(aws_subnet.database) == 2
    error_message = "single: one NAT, two app and two database subnets"
  }
  assert {
    condition     = alltrue([for s in aws_subnet.public : s.map_public_ip_on_launch == false])
    error_message = "no automatic public IPs"
  }
  assert {
    condition     = aws_internet_gateway.this != null
    error_message = "IGW is required by CloudFront VPC origins"
  }
  assert {
    condition     = aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" && length(aws_vpc_endpoint.interface) == 0
    error_message = "S3 gateway endpoint always, interface endpoints only on request"
  }
}

run "per_az_nat_and_endpoints" {
  command = plan
  variables {
    nat_mode            = "per_az"
    interface_endpoints = ["bedrock-runtime", "ecr.api", "ecr.dkr", "logs", "secretsmanager", "sqs"]
  }
  assert {
    condition     = length(aws_nat_gateway.this) == 2
    error_message = "per_az: one NAT per AZ"
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 6 && aws_vpc_endpoint.interface["bedrock-runtime"].service_name == "com.amazonaws.ap-southeast-2.bedrock-runtime"
    error_message = "interface endpoints created per service"
  }
}

run "no_nat" {
  command = plan
  variables {
    nat_mode = "none"
  }
  assert {
    condition     = length(aws_nat_gateway.this) == 0 && length(aws_eip.nat) == 0
    error_message = "none: no NAT gateway and no EIP"
  }
}

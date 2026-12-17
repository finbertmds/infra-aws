mock_provider "aws" {}

variables {
  ssh_cidr       = "192.0.2.1/32"
  ssh_public_key = "ssh-ed25519 mock"
}

run "sydney_lab" {
  command = plan
  assert {
    condition     = output.region == "ap-southeast-2" && aws_instance.lab.instance_initiated_shutdown_behavior == "stop"
    error_message = "Expected Sydney and EC2 stop on guest shutdown."
  }
  assert {
    condition     = alltrue([for s in ["OnBootSec=4h", "Unit=poweroff.target", "systemctl enable --now lab-stop.timer"] : strcontains(local.bootstrap, s)])
    error_message = "Missing boot timer configuration."
  }
  assert {
    condition     = one(aws_security_group.lab.ingress).from_port == 22 && one(aws_security_group.lab.ingress).to_port == 22 && one(one(aws_security_group.lab.ingress).cidr_blocks) == var.ssh_cidr
    error_message = "Expected SSH only from the supplied IP."
  }
}

run "public_ip_output" {
  command = plan
  override_resource {
    target          = aws_instance.lab
    override_during = plan
    values          = { public_ip = "203.0.113.20" }
  }
  assert {
    condition     = output.public_ip == "203.0.113.20"
    error_message = "Expected the public IP of the lab instance."
  }
}

run "custom_instance_type" {
  command = plan
  variables {
    instance_type = "t3.large"
  }
  assert {
    condition     = aws_instance.lab.instance_type == "t3.large"
    error_message = "Expected EC2 to use the configured instance type."
  }
}

run "reject_public_ssh" {
  command = plan
  variables {
    ssh_cidr = "0.0.0.0/0"
  }
  expect_failures = [var.ssh_cidr]
}

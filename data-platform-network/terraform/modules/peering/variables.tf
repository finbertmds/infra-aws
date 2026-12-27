variable "name" {
  description = "Name of the link, used in tags and rule descriptions."
  type        = string
}

variable "client" {
  description = "Side that opens connections."
  type = object({
    account_id        = string
    subnet_id         = string
    security_group_id = string
  })
}

variable "server" {
  description = "Side that accepts connections on ports."
  type = object({
    account_id          = string
    subnet_id           = string
    security_group_id   = string
    private_dns_zone_id = optional(string)
  })
}

variable "ports" {
  description = "Label => TCP port opened on the server security group."
  type        = map(number)
}

variable "open_client_egress" {
  description = "Also open the ports in the outbound rules of the client security group. Needed when that group does not allow all outbound traffic."
  type        = bool
  default     = false
}

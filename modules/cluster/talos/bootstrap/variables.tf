variable "client_configuration" {
  type = object({
    ca_certificate     = string
    client_certificate = string
    client_key         = string
  })
  sensitive   = true
  description = "Talos client certificates produced by the config module."
}

variable "endpoint" {
  type        = string
  description = "Address the Talos API of a control plane node is reached at: its public IP, or its private IP when the cluster's APIs are private."
}

variable "private_ip" {
  type        = string
  description = "Private IP of the same control plane node, used as the Talos node address."
}

variable "config_output_path" {
  type        = string
  default     = null
  description = "Directory to write the generated kubeconfig into. Null writes nothing; the kubeconfig is an output regardless."
}

output "teleport_proxy_addr" {
  description = "The Teleport proxy, as tsh and agents take it."
  value       = module.teleport.proxy_addr
}

output "teleport_public_ip" {
  description = "The proxy's Elastic IP. teleport.pfenerty.dev and *.teleport.pfenerty.dev must resolve to it (Cloudflare, DNS-only)."
  value       = module.teleport.public_ip
}

output "teleport_instance_id" {
  description = "The Teleport server's instance, for aws ssm start-session --target."
  value       = module.teleport.instance_id
}

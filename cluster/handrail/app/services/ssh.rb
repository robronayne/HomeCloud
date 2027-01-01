# Each machine accepts this key for one program only, which checks what is asked for. See
# cluster/ansible/roles/handrail/files/homecloud-handrail.sh
module Ssh
  def ssh(name, request)
    machine = name == "vm" ? Settings[:vm] : Settings.machines.fetch(name)
    ssh = Settings[:ssh]
    ["ssh", "-i", "#{ssh[:folder]}/key", "-p", machine[:port] || 22,
     "-o", "UserKnownHostsFile=#{ssh[:folder]}/known_hosts #{ssh[:folder]}-vm/known_hosts",
     "-o", "StrictHostKeyChecking=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
     "-o", "ServerAliveInterval=10", "-o", "LogLevel=ERROR",
     "#{ssh[:user]}@#{machine[:address]}", request]
  end
end

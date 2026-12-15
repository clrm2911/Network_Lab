# Lab network 10.10.40.0/24 on a VirtualBox internal network, so that only our
# isc-dhcp-server answers DHCP on it. The first NIC is Vagrant's NAT (apt, ssh).
Vagrant.configure("2") do |config|
  config.vm.box = "bento/ubuntu-24.04"

  lab = { "dns1" => "10.10.40.20", "dns2" => "10.10.40.26", "db" => "10.10.40.31",
          "web1" => "10.10.40.41", "dhcp" => "10.10.40.120", "client" => nil }
  balancer = { "backend1" => "10.10.40.51", "backend2" => "10.10.40.52", "lb" => "10.10.40.27" }
  groups = { "lab_dns" => %w[dns1 dns2] }

  lab.merge(balancer).each do |name, ip|
    config.vm.define name, autostart: lab.key?(name) do |m|
      m.vm.hostname = name
      m.vm.provider("virtualbox") { |v| v.memory = name == "db" ? 1536 : 512 }
      if ip
        m.vm.network "private_network", ip: ip, virtualbox__intnet: "netlab"
      else
        # client: Ansible configures this NIC to use DHCP
        m.vm.network "private_network", auto_config: false, virtualbox__intnet: "netlab"
      end

      # Run Ansible once, after the last VM of each set is up.
      playbook = { "client" => "site.yml", "lb" => "loadbalancer.yml" }[name]
      next unless playbook
      m.vm.provision "ansible" do |a|
        a.playbook = "ansible/#{playbook}"
        a.compatibility_mode = "2.0"
        a.limit = "all"
        a.groups = groups
      end
    end
  end
end

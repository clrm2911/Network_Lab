# Linux network services lab

![CI](https://github.com/clrm2911/Network_Lab/actions/workflows/ci.yml/badge.svg)

A Linux network services lab (DHCP, primary/secondary DNS, HTTPS web server, MySQL behind an SSH tunnel and an Apache load balancer) built as Infrastructure as Code: Vagrant defines the VMs, Ansible roles configure them, and GitHub Actions tests every push by applying the playbooks to nine systemd containers.

It started as a university networking assignment and was rebuilt as a reproducible project: `vagrant up` creates the lab and `tests/run.sh` checks every service, including failover.

**Stack:** Ansible, Vagrant + VirtualBox, Ubuntu 24.04, Bind9, isc-dhcp-server, Apache + PHP, MySQL in Docker, ufw, systemd, GitHub Actions.

## Architecture

```mermaid
flowchart LR
  subgraph net["Lab network 10.10.40.0/24"]
    client["client<br/>DHCP .180-.199"]
    dhcp["dhcp .120<br/>isc-dhcp, file repository"]
    dns1["dns1 .20<br/>Bind9 primary"]
    dns2["dns2 .26<br/>Bind9 secondary"]
    web1["web1 .41<br/>Apache + PHP"]
    db["db .31<br/>MySQL in Docker, ufw"]
    subgraph optional["load balancer workshop (optional)"]
      lb["lb .27<br/>mod_proxy_balancer"]
      b1["backend1 .51"]
      b2["backend2 .52"]
    end
  end
  dhcp -. "lease, DNS .20/.26" .-> client
  client -- DNS --> dns1
  client -- DNS --> dns2
  dns1 -- "zone transfer" --> dns2
  client -- "HTTPS www / HTTP intranet" --> web1
  web1 == "SSH tunnel to MySQL :3306" ==> db
  client -- "scp" --> dhcp
  client -- HTTP --> lb
  lb --> b1
  lb --> b2
```

| VM | IP | What it does |
|----|----|--------------|
| `dns1` | 10.10.40.20 | Authoritative primary for `networkinglinux.com` |
| `dns2` | 10.10.40.26 | Secondary; transfers the zone from `dns1` |
| `db` | 10.10.40.31 | MySQL 5.7 container on loopback; ufw allows only SSH |
| `web1` | 10.10.40.41 | `www` (HTTP redirects to HTTPS, self-signed) and `intranet` (HTTP, reads the DB through a systemd SSH tunnel) |
| `dhcp` | 10.10.40.120 | DHCP range .180-.199; `~vagrant/repositorio` for `scp` |
| `client` | from DHCP | Linux test client |
| `lb` | 10.10.40.27 | Apache balancer (`byrequests`) |
| `backend1`, `backend2` | .51, .52 | Pages that say which backend answered |

Not included: the original setup's Windows client, its page images, the client menu script and the
files kept in the repository folder.

## Run it

Needs Vagrant, VirtualBox and Ansible on the same Linux or macOS host (about 4.5 GB of free RAM, 6 GB with the balancer).

```sh
ansible-galaxy collection install -r ansible/requirements.yml
cp ansible/group_vars/all/secrets.yml.example ansible/group_vars/all/secrets.yml
$EDITOR ansible/group_vars/all/secrets.yml    # set both passwords

vagrant up                        # core lab
vagrant up backend1 backend2 lb   # load balancer workshop
vagrant provision client          # re-apply site.yml (use "lb" for the balancer)
```

Database passwords are applied only when the MySQL volume is first created. To change them later,
`vagrant destroy db` and bring it up again.

Each VM also has a NAT interface for Vagrant and package installs, so unlike the assignment the lab is
not cut off from the internet.

## Check it

From `vagrant ssh client`:

```sh
ip a                                            # lab NIC has an address in .180-.199
dig +short www.networkinglinux.com              # 10.10.40.41
curl -I http://www.networkinglinux.com          # 301 to https
curl -k https://www.networkinglinux.com
curl http://intranet.networkinglinux.com        # Ana, Luis, Carlos from MySQL
nc -zv -w5 10.10.40.31 3306                     # must fail
scp somefile.pdf vagrant@10.10.40.120:repositorio/
```

## Failover tests

**DNS primary down**

```sh
vagrant ssh dns1 -c 'sudo systemctl stop named'
vagrant ssh client -c 'sudo resolvectl flush-caches; dig +short @10.10.40.26 www.networkinglinux.com; curl -k https://www.networkinglinux.com'
vagrant ssh dns1 -c 'sudo systemctl start named'
```

**Load balancer backend down**

```sh
vagrant ssh client -c 'for i in 1 2 3 4; do curl -s 10.10.40.27 | grep h1; done'   # alternates 1, 2
vagrant ssh backend2 -c 'sudo systemctl stop apache2'
vagrant ssh client -c 'for i in 1 2 3 4; do curl -s 10.10.40.27 | grep h1; done'   # only 1
vagrant ssh backend2 -c 'sudo systemctl start apache2'   # Apache retries a failed member after 60 s
```

**SSH tunnel killed**

```sh
vagrant ssh web1 -c 'sudo systemctl kill tunnel-db; sleep 8; systemctl is-active tunnel-db'
vagrant ssh client -c 'curl http://intranet.networkinglinux.com'
```

## SSH port forwarding workshop

Not part of the playbooks. It blocks 80/443 on a web server, then reaches it through SSH:

```sh
vagrant ssh backend1 -c 'sudo sh /vagrant/services/firewall/ssh-forwarding-workshop.sh'
# inside `vagrant ssh client` (authenticate as the vagrant user of backend1):
ssh -L 8080:10.10.40.51:80 vagrant@10.10.40.51
# second client shell: curl http://localhost:8080
vagrant ssh backend1 -c 'sudo ufw disable'     # undo, or the balancer loses this backend
```

## How it's tested

```sh
tests/run.sh          # lint + container test; needs only Docker 28+ on a Linux host
tests/run.sh lint     # syntax check, ansible-lint, Vagrantfile syntax
```

CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs both on every push and pull request.

The container test stands in nine systemd containers (Ubuntu 24.04) for the VMs, each with a NAT and a
lab NIC, applies `site.yml` and `loadbalancer.yml`, and fails unless all of these hold:

- the placeholder passwords are rejected
- both DNS servers answer, the secondary authoritatively; the site stays reachable by name with the primary stopped
- a DHCP client gets an address in .180-.199 with both DNS servers and the domain
- HTTP redirects to HTTPS; the intranet lists the MySQL rows, also after the SSH tunnel is killed
- on `db`, port 22 is reachable while a listening test port and 3306 are not
- `scp` into the repository works
- the balancer alternates between backends and survives one stopping
- a second run of each playbook changes nothing

It uses privileged containers, the host's Docker socket and the 10.10.40.0/24 subnet, so run it on a
machine you don't mind that on, such as a VM.

**The Vagrant path itself is untested.** The `Vagrantfile` is only syntax-checked; it has never booted
VirtualBox VMs. The containers also don't cover `netplan apply` on the client (the file is generated and
validated, not applied), reboots, or the SSH forwarding workshop script.

The lab is for learning: self-signed certificate, MySQL 5.7 (end of life), password SSH left at the box defaults.

## Layout

```
services/   configs and site content that Ansible copies to the VMs
ansible/    site.yml (final project), loadbalancer.yml, roles
tests/      container test harness, run by CI
```

#!/bin/bash
# Runs inside the controller container (see run.sh).
set -euo pipefail
mode=${1:-all}
cp -r /src /tmp/repo
rm -f /tmp/repo/ansible/group_vars/all/secrets.yml   # never test with real passwords
cd /tmp/repo

lint() {
  for p in site.yml loadbalancer.yml; do (cd ansible && ansible-playbook --syntax-check "$p"); done
  ruby -c Vagrantfile
  ansible-lint ansible/
}

# name:last-octet on the lab network
NODES="dns1:20 dns2:26 db:31 web1:41 dhcp:120 client:200 backend1:51 backend2:52 lb:27"

cleanup() {
  docker ps -aq --filter label=nl-test | xargs -r docker rm -fv >/dev/null
  docker network ls -q --filter label=nl-test | xargs -r docker network rm >/dev/null
}

start_nodes() {
  docker build -q -t nl-test-node -f tests/node.Dockerfile tests >/dev/null
  cleanup
  # Two NICs per node, like the Vagrant VMs: NAT (default route) and the lab network.
  # The lab network is not --internal: Docker would then drop DHCP discovers (source 0.0.0.0).
  docker network create --label nl-test nl-test-nat >/dev/null
  docker network create --label nl-test --subnet 10.10.40.0/24 nl-test-lab >/dev/null
  for n in $NODES; do
    name=${n%:*}
    volumes=()
    # Docker-in-Docker on db needs real filesystems for its storage.
    [ "$name" = db ] && volumes=(-v /var/lib/docker -v /var/lib/containerd)
    docker create --privileged --cgroupns=private --label nl-test --name "nl-test-$name" --hostname "$name" \
      --network nl-test-nat "${volumes[@]}" nl-test-node >/dev/null
    docker network connect --gw-priority -1 --ip "10.10.40.${n#*:}" nl-test-lab "nl-test-$name"
    docker start "nl-test-$name" >/dev/null
  done
  {
    echo '[lab_dns]'; for h in dns1 dns2; do echo "$h ansible_host=nl-test-$h"; done
    echo '[others]'; for h in db web1 dhcp client backend1 backend2 lb; do echo "$h ansible_host=nl-test-$h"; done
    echo '[all:vars]'; echo 'ansible_connection=community.docker.docker'
  } > /tmp/hosts.ini
  printf 'db_password: %s\ndb_root_password: %s\n' "$(openssl rand -hex 12)" "$(openssl rand -hex 12)" > /tmp/vars.yml
}

# netplan apply needs a real networkd, so that one task is skipped.
play() { (cd ansible && ansible-playbook -f 10 -i /tmp/hosts.ini -e @/tmp/vars.yml --skip-tags netplan_apply "$@"); }

on() { docker exec "nl-test-$1" bash -c "$2"; }
step() { echo; echo "=== $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }
# expect <description> <node> <command>: the command must succeed.
expect() { on "$2" "$3" >/dev/null 2>&1 && ok "$1" || { on "$2" "$3" || true; fail "$1"; }; }
# refute <description> <node> <command>: the command must fail.
refute() { if on "$2" "$3" >/dev/null 2>&1; then fail "$1"; else ok "$1"; fi; }
# retry: like expect, for things that need time to converge.
retry() { for _ in $(seq 45); do on "$2" "$3" >/dev/null 2>&1 && { ok "$1"; return; }; sleep 2; done; expect "$@"; }

WWW='curl -sk --max-time 10 --resolve www.networkinglinux.com:443:10.10.40.41 https://www.networkinglinux.com/'
INTRANET='curl -s --max-time 10 --resolve intranet.networkinglinux.com:80:10.10.40.41 http://intranet.networkinglinux.com/'
ROWS='<p>Ana</p><p>Luis</p><p>Carlos</p>'

checks() {
  step "DNS and zone transfer"
  for s in 20 26; do for h in www intranet; do
    retry "10.10.40.$s answers $h" client "[ \"\$(dig +short @10.10.40.$s $h.networkinglinux.com)\" = 10.10.40.41 ]"
  done; done
  expect "secondary is authoritative" client "dig +norec @10.10.40.26 www.networkinglinux.com | grep -E 'flags:[^;]* aa[ ;]'"

  step "DHCP lease"
  on client 'printf "#!/bin/sh\n[ \$1 = bound ] && echo \"\$ip|\$dns|\$domain\"\n" > /tmp/lease.sh; chmod +x /tmp/lease.sh'
  iface=$(on client "ip -o -4 addr show | awk '/ 10\\.10\\.40\\./{print \$2; exit}'")
  lease=$(on client "busybox udhcpc -i $iface -n -q -f -s /tmp/lease.sh -O dns -O domain") || fail "no DHCP lease on $iface"
  echo "$lease"
  [[ $lease =~ ^10\.10\.40\.(18|19)[0-9]\|10\.10\.40\.20\ 10\.10\.40\.26\|networkinglinux\.com$ ]] || fail "unexpected lease"
  ok "address in .180-.199, both DNS servers, domain"
  expect "client netplan names the lab NIC and is valid" client "grep -q ' $iface:' /etc/netplan/99-lab.yaml && netplan generate"

  step "Web"
  expect "http redirects to https" client "curl -sI -H 'Host: www.networkinglinux.com' http://10.10.40.41/ | tr -d '\r' | grep -x 'Location: https://www.networkinglinux.com/'"
  expect "https serves the site" client "$WWW | grep 'Bienvenido a Networking Linux'"
  retry "intranet lists the MySQL rows" client "$INTRANET | grep -F '$ROWS'"

  step "SSH tunnel restarts"
  pid=$(on web1 'systemctl show -p MainPID --value tunnel-db')
  on web1 "kill $pid"
  retry "tunnel-db is back with a new PID" web1 "p=\$(systemctl show -p MainPID --value tunnel-db); [ \$p != 0 ] && [ \$p != $pid ]"
  retry "intranet works again" client "$INTRANET | grep -F '$ROWS'"

  step "Firewall on db"
  # A real listener, so that "blocked" means the firewall and not "nothing there".
  on db 'systemd-run --quiet --unit=probe python3 -m http.server 8000'
  retry "probe listens on db" db 'curl -sf 127.0.0.1:8000'
  expect "22 reachable" client 'nc -z -w3 10.10.40.31 22'
  refute "8000 blocked despite a listener" client 'nc -z -w3 10.10.40.31 8000'
  refute "3306 not reachable" client 'nc -z -w3 10.10.40.31 3306'
  expect "ufw active" db 'ufw status | grep -x "Status: active"'
  expect "DOCKER-USER drops 3306" db 'iptables -S DOCKER-USER | grep -- "--dport 3306 -j DROP"'
  on db 'systemctl stop probe'

  step "File repository"
  expect "client can scp to the DHCP server" client 'su vagrant -c "cd /tmp && echo hi > a.pdf && scp -q -o StrictHostKeyChecking=accept-new a.pdf vagrant@10.10.40.120:repositorio/ && ssh vagrant@10.10.40.120 test -s repositorio/a.pdf"'

  step "DNS failover"
  on client 'printf "nameserver 10.10.40.20\nnameserver 10.10.40.26\n" > /etc/resolv.conf'
  on dns1 'systemctl stop named'
  refute "primary is down" client 'dig +time=2 +tries=1 @10.10.40.20 www.networkinglinux.com'
  expect "site still reachable by name" client "curl -sk --max-time 20 https://www.networkinglinux.com/ | grep 'Bienvenido'"
  on dns1 'systemctl start named'

  step "Load balancer failover"
  four='for i in 1 2 3 4; do curl -s --max-time 10 10.10.40.27 | grep -o "WEB [12]</h1>"; done'
  retry "requests alternate between backends" client "r=\$($four); [ \$(grep -c 'WEB 1' <<<\"\$r\") = 2 ] && [ \$(grep -c 'WEB 2' <<<\"\$r\") = 2 ]"
  on backend2 'systemctl stop apache2'
  expect "all requests go to backend1" client "r=\$($four); [ \$(grep -c 'WEB 1' <<<\"\$r\") = 4 ]"
  on backend2 'systemctl start apache2'
}

integration() {
  trap cleanup EXIT
  start_nodes

  step "Placeholder passwords are rejected"
  printf 'db_password: CHANGE_ME\ndb_root_password: CHANGE_ME\n' > /tmp/bad.yml
  if (cd ansible && ansible-playbook -i /tmp/hosts.ini -e @/tmp/bad.yml --limit db site.yml > /tmp/bad.log); then fail "CHANGE_ME accepted"; fi
  grep -q 'set real passwords' /tmp/bad.log || { cat /tmp/bad.log; fail "failed for another reason"; }
  ok "rejected"

  step "Apply playbooks"
  play site.yml
  play loadbalancer.yml

  checks

  step "Idempotence"
  for p in site.yml loadbalancer.yml; do
    play "$p" | tee /tmp/second.log
    if sed -n '/PLAY RECAP/,$p' /tmp/second.log | grep -E '(changed|failed|unreachable)=[1-9]'; then fail "$p is not idempotent"; fi
    ok "$p changed nothing"
  done
  step "ALL CHECKS PASSED"
}

case $mode in
  lint) lint ;;
  test) integration ;;
  all) lint; integration ;;
  *) fail "usage: run.sh [all|lint|test]" ;;
esac

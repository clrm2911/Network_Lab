#!/bin/sh
# SSH port forwarding workshop, run on a web server (e.g. backend1). Not applied by Ansible.
set -eu
ufw deny 80
ufw deny 443
ufw allow 22
ufw --force enable   # --force added so it does not prompt
ufw status
# Then, from the client:  ssh -L 8080:<server-ip>:80 <user>@<server-ip>
# and browse http://localhost:8080

#!/usr/bin/env bash
# SNA Step 3: firewall, SSH key authentication, security checks, backup and recovery (local Ubuntu VM)
# Safe to run twice. Does not change passwords and does not disable password login.

run()   { printf '$ %s\n' "$*"; eval "$*"; echo; }
pause() { echo; echo ">>> TAKE SCREENSHOT NOW"; read -r -p "Press Enter when done..." _; clear; }
cd /tmp
export PAGER=cat
TS=$(date +%Y%m%d_%H%M%S)

echo "Please wait: asking for sudo and applying security settings..."
sudo -v || exit 1
export DEBIAN_FRONTEND=noninteractive
sudo apt-get install -y -qq ufw openssh-server >/dev/null 2>&1

# ---- firewall: deny all incoming, allow only SSH and the app's web port ----
sudo ufw default deny incoming >/dev/null
sudo ufw default allow outgoing >/dev/null
sudo ufw allow 22/tcp comment 'SSH' >/dev/null
sudo ufw allow 8090/tcp comment 'Agent web app via Nginx' >/dev/null
sudo ufw --force enable >/dev/null

# ---- SSH: install public key (if you copied one) and harden settings ----
mkdir -p ~/.ssh && chmod 700 ~/.ssh
touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
if [ -f "$HOME/sna_key.pub" ]; then
  grep -qF "$(cat "$HOME/sna_key.pub")" ~/.ssh/authorized_keys || cat "$HOME/sna_key.pub" >> ~/.ssh/authorized_keys
fi
sudo mkdir -p /etc/ssh/sshd_config.d
printf 'PubkeyAuthentication yes\nPermitRootLogin no\nMaxAuthTries 3\nX11Forwarding no\n' | sudo tee /etc/ssh/sshd_config.d/99-hardening.conf >/dev/null
sudo sshd -t && sudo systemctl restart ssh

# ---- backups (database dump + app/config archive; secrets file is NOT included) ----
sudo -u postgres pg_dump agentdb | sudo -u agentapp tee /opt/agentapp/backups/agentdb_$TS.sql >/dev/null
sudo tar czf /opt/agentapp/backups/config_$TS.tgz /opt/agentapp/app /etc/nginx/sites-available/agentapp /etc/systemd/system/agentapp.service 2>/dev/null
sudo sh -c 'chown agentapp:agentdev /opt/agentapp/backups/*; chmod 600 /opt/agentapp/backups/*'
LATEST=$(sudo sh -c 'ls -t /opt/agentapp/backups/agentdb_*.sql | head -1')

# ---- recovery test: restore the dump into a separate test database ----
sudo -u postgres dropdb --if-exists agentdb_restore
sudo -u postgres createdb -O agentuser agentdb_restore
clear

echo "=== PART 1: Firewall rules (only SSH and the app port are open) ==="
run "sudo ufw status verbose"
pause

echo "=== PART 2: Listening ports (the app itself only listens on localhost) ==="
run "sudo ss -tlnp | awk 'NR==1 || /:(22|8090|8100)[[:space:]]/'"
pause

echo "=== PART 3: SSH key authentication and hardened SSH settings ==="
run "ls -ld ~/.ssh; ls -l ~/.ssh/authorized_keys"
run "ssh-keygen -lf ~/.ssh/authorized_keys"
run "sudo sshd -T | grep -E '^(pubkeyauthentication|permitrootlogin|maxauthtries|x11forwarding) '"
pause

echo "=== PART 4: Secrets and service security ==="
run "sudo grep -rnE 'AIza|AQ\\.' /opt/agentapp/app/app.py || echo 'No API key found in the source code'"
run "sudo ls -l /opt/agentapp/agent.env"
run "ps -o user,cmd -C python | grep app.py"
run "systemctl show agentapp -p User -p NoNewPrivileges -p PrivateTmp"
pause

echo "=== PART 5: Backup ==="
run "sudo ls -lh /opt/agentapp/backups"
pause

echo "=== PART 6: Recovery (restore the backup into a test database) ==="
run "sudo cat $LATEST | sudo -u postgres psql -q -d agentdb_restore"
run "sudo -u postgres psql -d agentdb -c 'SELECT count(*) AS rows_in_original FROM agent_requests'"
run "sudo -u postgres psql -d agentdb_restore -c 'SELECT count(*) AS rows_after_restore FROM agent_requests'"
pause

echo "Step 3 finished."

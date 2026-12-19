#!/usr/bin/env bash
# SNA Assignment - Step 1: infrastructure specs, network config, server software, users, monitoring
# Runs on the local Ubuntu VM (safe to run twice). No passwords are used or stored.

run()   { printf '$ %s\n' "$*"; eval "$*"; echo; }
pause() { echo; echo ">>> TAKE SCREENSHOT NOW"; read -r -p "Press Enter when done..." _; clear; }

echo "Please wait: asking for sudo and installing packages (about 2-4 minutes)..."
sudo -v || exit 1
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq >/dev/null 2>&1
sudo apt-get install -y -qq nginx python3-venv python3-pip curl ufw htop >/dev/null 2>&1

# users, groups, folders (no passwords involved)
getent group agentdev >/dev/null || sudo groupadd agentdev
id agentapp >/dev/null 2>&1 || sudo useradd --system --create-home --home-dir /opt/agentapp --shell /usr/sbin/nologin --gid agentdev agentapp
sudo usermod -aG agentdev "$USER"
sudo mkdir -p /opt/agentapp/app /opt/agentapp/backups
sudo chown -R agentapp:agentdev /opt/agentapp
sudo chmod 750 /opt/agentapp
sudo chmod 770 /opt/agentapp/app
sudo chmod 700 /opt/agentapp/backups
[ -x /opt/agentapp/venv/bin/python ] || sudo -u agentapp python3 -m venv /opt/agentapp/venv
clear

echo "=== PART 1: Infrastructure specifications (CPU, RAM, storage, OS) ==="
run "hostnamectl | grep -E 'Static hostname|Operating System|Kernel|Virtualization'"
run "lscpu | grep -E '^CPU\(s\)|Model name'"
run "free -h"
run "df -h /"
pause

echo "=== PART 2: Network configuration (IP addresses and interfaces) ==="
run "ip -br a"
run "ip route"
run "grep -v '^#' /etc/resolv.conf | head -3"
run "sudo ss -tlnp | head -12"
pause

echo "=== PART 3: Installed software and Python environment ==="
run "nginx -v 2>&1"
run "python3 --version"
run "pip3 --version"
run "/opt/agentapp/venv/bin/python --version"
pause

echo "=== PART 4: Web server (Nginx) status ==="
run "systemctl is-active nginx"
run "sudo nginx -t 2>&1"
run "curl -sI http://localhost | head -3"
pause

echo "=== PART 5: Linux users, groups and permissions ==="
run "id agentapp"
run "getent group agentdev"
run "ls -ld /opt/agentapp /opt/agentapp/app /opt/agentapp/backups"
run "getent passwd agentapp"
pause

echo "=== PART 6: Server monitoring commands ==="
run "uptime"
run "top -bn1 | head -12"
run "ps aux --sort=-%mem | head -6"
pause

echo "Step 1 finished."

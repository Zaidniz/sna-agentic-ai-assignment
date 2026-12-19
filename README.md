# Agentic AI Server Assistant (SNA Assignment)

Student: Zaid Nizamani | Roll No: 2K23/IT/171 | Course: System and Network Administration

## What it is
A small AI agent web app. The user types an instruction; the agent (Google Gemini LLM)
decides which tool to call and answers. Every request is stored in PostgreSQL.

Tools: `calculate` (safe math), `system_status` (uptime, load, memory, disk), `current_time`.

## Files
- `app.py` - the whole application (Python standard library + psycopg2). Listens on 127.0.0.1:8100.
- `scripts/sna1_server.sh` - specs, network info, Nginx/Python install, users and permissions, monitoring.
- `scripts/sna2_agent.sh` - PostgreSQL + restricted DB user, env file, systemd service, Nginx proxy (port 8090).
- `scripts/sna2_diag.sh`, `scripts/sna2_retry.sh` - helper scripts used to fix the model name and retake screenshots.
- `scripts/sna2_speedfix.sh` - adds retry logic (already included in app.py here) and picks a fast working model.
- `scripts/sna3_security.sh` - ufw firewall, SSH key auth and hardening, backup and recovery test.

## Configuration (no secrets in the code)
The app reads these environment variables, supplied by systemd from `/opt/agentapp/agent.env` (mode 600):
`GEMINI_API_KEY`, `GEMINI_MODEL`, `DB_HOST`, `DB_NAME`, `DB_USER`, `DB_PASSWORD`.
The Gemini key is typed or read from a temporary file at install time; the database password is generated randomly.

## Run
`bash scripts/sna1_server.sh`, then `bash scripts/sna2_agent.sh`, then `bash scripts/sna3_security.sh`
on Ubuntu 26.04. Browse to `http://<server>:8090`, or POST JSON `{"instruction": "..."}` to `/api/agent`.

## Note
The server in this submission was a local VirtualBox Ubuntu VM, not a cloud VM.

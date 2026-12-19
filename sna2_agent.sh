#!/usr/bin/env bash
# SNA Step 2: Agentic AI app + PostgreSQL + Nginx reverse proxy (local Ubuntu VM)
# Secrets are typed at a hidden prompt or generated; none are stored in this script.

run()   { printf '$ %s\n' "$*"; eval "$*"; echo; }
pause() { echo; echo ">>> TAKE SCREENSHOT NOW"; read -r -p "Press Enter when done..." _; clear; }
cd /tmp
ENVF=/opt/agentapp/agent.env

# ---- secrets: Gemini key (hidden prompt), database password (generated) ----
sudo -v || exit 1
KEY=""
if [ -f "$HOME/gemini.key" ]; then
  KEY=$(tr -cd 'A-Za-z0-9_.-' < "$HOME/gemini.key")
  echo "Using the key from ~/gemini.key (delete that file when the script finishes)."
elif sudo test -f "$ENVF"; then
  read -r -s -p "Gemini API key (press Enter to keep the saved one): " KEY; echo
else
  read -r -s -p "Paste your Gemini API key (hidden): " KEY; echo
  [ -z "$KEY" ] && { echo "A key is required the first time."; exit 1; }
fi

echo "Please wait: installing PostgreSQL and setting everything up (3-5 minutes)..."
export DEBIAN_FRONTEND=noninteractive
sudo apt-get update -qq >/dev/null 2>&1
sudo apt-get install -y -qq postgresql python3-psycopg2 curl >/dev/null 2>&1
sudo systemctl enable --now postgresql >/dev/null 2>&1

# python venv may use the system psycopg2 package
sudo sed -i 's/include-system-site-packages = false/include-system-site-packages = true/' /opt/agentapp/venv/pyvenv.cfg

# database password: reuse if env file exists, else generate
if sudo test -f "$ENVF"; then
  DBPW=$(sudo grep '^DB_PASSWORD=' "$ENVF" | cut -d= -f2-)
  OLDKEY=$(sudo grep '^GEMINI_API_KEY=' "$ENVF" | cut -d= -f2-)
  [ -z "$KEY" ] && KEY="$OLDKEY"
else
  DBPW=$(openssl rand -hex 16)
fi

# ---- database, restricted user, table ----
sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='agentuser'" | grep -q 1 || sudo -u postgres psql -qc "CREATE ROLE agentuser LOGIN"
sudo -u postgres psql -qc "ALTER ROLE agentuser PASSWORD '$DBPW'"
sudo -u postgres psql -tAc "SELECT 1 FROM pg_database WHERE datname='agentdb'" | grep -q 1 || sudo -u postgres createdb -O agentuser agentdb
sudo -u postgres psql -qc "REVOKE ALL ON DATABASE agentdb FROM PUBLIC"
PGPASSWORD="$DBPW" psql -q -h 127.0.0.1 -U agentuser -d agentdb -c "CREATE TABLE IF NOT EXISTS agent_requests (id SERIAL PRIMARY KEY, created_at TIMESTAMPTZ DEFAULT now(), user_prompt TEXT NOT NULL, tools_used TEXT, final_answer TEXT, status TEXT)"

# ---- environment file (secrets live here, not in the code) ----
printf 'GEMINI_API_KEY=%s\nGEMINI_MODEL=gemini-2.5-flash\nDB_HOST=127.0.0.1\nDB_NAME=agentdb\nDB_USER=agentuser\nDB_PASSWORD=%s\n' "$KEY" "$DBPW" | sudo tee "$ENVF" >/dev/null
sudo chown agentapp:agentdev "$ENVF"; sudo chmod 600 "$ENVF"
KEY=""; DBPW=""

# ---- application code ----
sudo tee /opt/agentapp/app/app.py >/dev/null <<'PYEOF'
import os, json, ast, operator, shutil, time, urllib.request, urllib.error
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
import psycopg2

KEY = os.environ.get("GEMINI_API_KEY", "")
MODEL = os.environ.get("GEMINI_MODEL", "gemini-2.5-flash")
DB = dict(host=os.environ.get("DB_HOST", "127.0.0.1"), dbname=os.environ.get("DB_NAME", "agentdb"),
          user=os.environ.get("DB_USER", "agentuser"), password=os.environ.get("DB_PASSWORD", ""))
URL = "https://generativelanguage.googleapis.com/v1beta/models/%s:generateContent" % MODEL

# ---------- tools the agent can call ----------
OPS = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
       ast.Div: operator.truediv, ast.Pow: operator.pow, ast.Mod: operator.mod, ast.USub: operator.neg}

def _ev(n):
    if isinstance(n, ast.Constant) and isinstance(n.value, (int, float)):
        return n.value
    if isinstance(n, ast.BinOp) and type(n.op) in OPS:
        l, r = _ev(n.left), _ev(n.right)
        if isinstance(n.op, ast.Pow) and abs(r) > 100:
            raise ValueError("exponent too large")
        return OPS[type(n.op)](l, r)
    if isinstance(n, ast.UnaryOp) and type(n.op) in OPS:
        return OPS[type(n.op)](_ev(n.operand))
    raise ValueError("unsupported expression")

def calculate(expression):
    return {"result": _ev(ast.parse(expression, mode="eval").body)}

def system_status():
    mem = {}
    for line in open("/proc/meminfo"):
        k, v = line.split(":", 1)
        mem[k] = int(v.split()[0])
    d = shutil.disk_usage("/")
    up = float(open("/proc/uptime").read().split()[0])
    return {"uptime_minutes": round(up / 60, 1),
            "load_average": [round(x, 2) for x in os.getloadavg()],
            "memory_total_mb": mem["MemTotal"] // 1024,
            "memory_available_mb": mem["MemAvailable"] // 1024,
            "disk_total_gb": round(d.total / 1e9, 1), "disk_free_gb": round(d.free / 1e9, 1)}

def current_time():
    return {"utc_time": time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime())}

TOOLS = {"calculate": calculate, "system_status": lambda **a: system_status(),
         "current_time": lambda **a: current_time()}

DECLS = [
    {"name": "calculate", "description": "Evaluate a math expression such as 12*(3+4).",
     "parameters": {"type": "object", "properties": {"expression": {"type": "string"}}, "required": ["expression"]}},
    {"name": "system_status", "description": "Get this server's uptime, load, memory and disk space."},
    {"name": "current_time", "description": "Get the current UTC date and time."},
]

# ---------- LLM call and agent loop ----------
def call_llm(contents):
    body = {"systemInstruction": {"parts": [{"text": "You are a server-admin assistant agent. Use the tools when they help, then answer briefly."}]},
            "contents": contents, "tools": [{"functionDeclarations": DECLS}]}
    req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "x-goog-api-key": KEY})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)

def run_agent(instruction):
    contents = [{"role": "user", "parts": [{"text": instruction}]}]
    used = []
    for _ in range(5):
        cand = call_llm(contents)["candidates"][0]["content"]
        parts = cand.get("parts", [])
        calls = [p["functionCall"] for p in parts if "functionCall" in p]
        if not calls:
            return "".join(p.get("text", "") for p in parts).strip(), used
        contents.append(cand)
        out = []
        for c in calls:
            name, args = c["name"], c.get("args", {})
            try:
                res = TOOLS[name](**args)
            except Exception as e:
                res = {"error": str(e)}
            used.append({"tool": name, "args": args, "result": res})
            out.append({"functionResponse": {"name": name, "response": {"result": res}}})
        contents.append({"role": "user", "parts": out})
    return "Stopped after too many tool steps.", used

# ---------- database ----------
def save(instruction, answer, used, status):
    con = psycopg2.connect(**DB)
    try:
        with con, con.cursor() as cur:
            cur.execute("INSERT INTO agent_requests (user_prompt, tools_used, final_answer, status) VALUES (%s,%s,%s,%s) RETURNING id",
                        (instruction, json.dumps(used), answer, status))
            return cur.fetchone()[0]
    finally:
        con.close()

def history(limit=10):
    con = psycopg2.connect(**DB)
    try:
        with con, con.cursor() as cur:
            cur.execute("SELECT id, created_at::text, user_prompt, tools_used, final_answer, status FROM agent_requests ORDER BY id DESC LIMIT %s", (limit,))
            return [dict(id=r[0], created_at=r[1], user_prompt=r[2], tools_used=json.loads(r[3]), final_answer=r[4], status=r[5]) for r in cur.fetchall()]
    finally:
        con.close()

# ---------- web interface ----------
PAGE = b"""<!doctype html><meta charset=utf-8><title>Agentic AI Server Assistant</title>
<style>body{font-family:sans-serif;max-width:760px;margin:30px auto;padding:0 12px}textarea{width:100%;height:70px}
pre{background:#f3f3f3;padding:8px;white-space:pre-wrap}button{padding:8px 16px}.h{border-top:1px solid #ccc;margin-top:12px;padding-top:6px}</style>
<h2>Agentic AI Server Assistant</h2>
<p>Ask me to do math or check this server (CPU load, memory, disk, time). I choose the tools myself.</p>
<textarea id=q placeholder="e.g. How much disk space is free on this server?"></textarea><br>
<button onclick=ask()>Send to agent</button> <span id=s></span><pre id=a></pre><h3>History (from PostgreSQL)</h3><div id=h></div>
<script>
async function ask(){s.textContent='thinking...';a.textContent='';
 const r=await fetch('/api/agent',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({instruction:q.value})});
 const j=await r.json();s.textContent='';a.textContent=(j.answer||j.error)+'\\n\\nTools used: '+JSON.stringify(j.tools_used||[]);load();}
async function load(){const r=await fetch('/api/history');const j=await r.json();h.innerHTML='';
 for(const x of j){const d=document.createElement('div');d.className='h';d.textContent='#'+x.id+' '+x.created_at+' | '+x.user_prompt+' -> '+x.final_answer;h.appendChild(d);}}
load();
</script>"""

class H(BaseHTTPRequestHandler):
    def _send(self, code, body, ctype="application/json"):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/":
            self._send(200, PAGE, "text/html")
        elif self.path == "/health":
            self._send(200, {"status": "ok"})
        elif self.path == "/api/history":
            try:
                self._send(200, history())
            except Exception as e:
                self._send(500, {"error": "database error: %s" % type(e).__name__})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/api/agent":
            return self._send(404, {"error": "not found"})
        try:
            n = int(self.headers.get("Content-Length", 0))
            if n > 4000:
                return self._send(413, {"error": "request too large"})
            instruction = str(json.loads(self.rfile.read(n)).get("instruction", "")).strip()[:1000]
        except Exception:
            return self._send(400, {"error": "bad request"})
        if not instruction:
            return self._send(400, {"error": "empty instruction"})
        used, status = [], "ok"
        try:
            answer, used = run_agent(instruction)
        except urllib.error.HTTPError as e:
            answer, status = "LLM API error: HTTP %s" % e.code, "error"
        except Exception as e:
            answer, status = "Agent error: %s" % type(e).__name__, "error"
        try:
            rid = save(instruction, answer, used, status)
        except Exception as e:
            rid = None
        self._send(200, {"id": rid, "answer": answer, "tools_used": used, "status": status})

    def log_message(self, *a):
        pass

if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 8100), H).serve_forever()
PYEOF
sudo chown agentapp:agentdev /opt/agentapp/app/app.py; sudo chmod 640 /opt/agentapp/app/app.py

# ---- systemd service ----
sudo tee /etc/systemd/system/agentapp.service >/dev/null <<'UNIT'
[Unit]
Description=Agentic AI demo application
After=network.target postgresql.service

[Service]
User=agentapp
Group=agentdev
EnvironmentFile=/opt/agentapp/agent.env
ExecStart=/opt/agentapp/venv/bin/python /opt/agentapp/app/app.py
Restart=on-failure
NoNewPrivileges=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
UNIT
sudo systemctl daemon-reload
sudo systemctl enable agentapp >/dev/null 2>&1
sudo systemctl restart agentapp

# ---- nginx reverse proxy on port 8090 ----
sudo tee /etc/nginx/sites-available/agentapp >/dev/null <<'NGX'
server {
    listen 8090;
    server_name _;
    location / {
        proxy_pass http://127.0.0.1:8100;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_read_timeout 90s;
    }
}
NGX
sudo ln -sf /etc/nginx/sites-available/agentapp /etc/nginx/sites-enabled/agentapp
sudo nginx -t >/dev/null 2>&1 && sudo systemctl reload nginx
sleep 3
clear

echo "=== PART 1: PostgreSQL database and restricted user ==="
run "sudo -u postgres psql -c '\\du agentuser'"
run "sudo -u postgres psql -c '\\l agentdb'"
run "sudo -u postgres psql -d agentdb -c '\\dt'"
pause

echo "=== PART 2: Application service, ports, and secrets (masked) ==="
run "systemctl is-active agentapp nginx postgresql"
run "sudo ss -tlnp | grep -E ':(8100|8090)[[:space:]]'"
run "sudo ls -l /opt/agentapp/agent.env"
run "sudo sed 's/=.*/=********/' /opt/agentapp/agent.env"
pause

echo "=== PART 3: Agent task 1 (calculator tool) ==="
run "curl -s -X POST http://localhost:8090/api/agent -H 'Content-Type: application/json' -d '{\"instruction\": \"What is 1234 * 5678?\"}' | python3 -m json.tool"
pause

echo "=== PART 4: Agent task 2 (system status tool) ==="
run "curl -s -X POST http://localhost:8090/api/agent -H 'Content-Type: application/json' -d '{\"instruction\": \"How much memory and disk space is free on this server?\"}' | python3 -m json.tool"
pause

echo "=== PART 5: Agent history stored in PostgreSQL ==="
run "sudo -u postgres psql -d agentdb -c \"SELECT id, left(user_prompt,45) AS request, left(final_answer,45) AS answer, status FROM agent_requests ORDER BY id DESC LIMIT 5\""
pause

echo "Step 2 finished."
echo "For the browser screenshot, run this in PowerShell on Windows, then open http://127.0.0.1:8090 :"
echo '& "C:\Program Files\Oracle\VirtualBox\VBoxManage.exe" controlvm vm1 natpf1 "web,tcp,127.0.0.1,8090,,8090"'

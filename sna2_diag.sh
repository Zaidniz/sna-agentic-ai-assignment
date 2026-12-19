#!/usr/bin/env bash
# SNA Step 2 repair: finds why the Gemini call returns HTTP 400, fixes the model name if needed,
# then retakes the agent screenshots. The API key is read from the protected env file and never printed.

run()   { printf '$ %s\n' "$*"; eval "$*"; echo; }
pause() { echo; echo ">>> TAKE SCREENSHOT NOW"; read -r -p "Press Enter when done..." _; clear; }
cd /tmp
export PAGER=cat
ENVF=/opt/agentapp/agent.env
BASE=https://generativelanguage.googleapis.com/v1beta

sudo -v || exit 1
if [ -f "$HOME/gemini.key" ]; then
  NEWKEY=$(tr -cd 'A-Za-z0-9_.-' < "$HOME/gemini.key")
  sudo sed -i "s|^GEMINI_API_KEY=.*|GEMINI_API_KEY=$NEWKEY|" "$ENVF"
  NEWKEY=""
  echo "Saved the key from ~/gemini.key into the protected env file."
fi
KEY=$(sudo grep '^GEMINI_API_KEY=' "$ENVF" | cut -d= -f2-)
CUR=$(sudo grep '^GEMINI_MODEL=' "$ENVF" | cut -d= -f2-)
echo "Key length: ${#KEY} characters, starts with: ${KEY:0:4} (the rest is not shown). Current model: $CUR"

test_model() {
  curl -s -o /tmp/g.json -w '%{http_code}' -H "Content-Type: application/json" -H "x-goog-api-key: $KEY" \
       -d '{"contents":[{"parts":[{"text":"Say OK"}]}]}' "$BASE/models/$1:generateContent"
}
errmsg() { python3 -c 'import json;d=json.load(open("/tmp/g.json"));print(d.get("error",{}).get("message","")[:160])' 2>/dev/null; }

echo "Checking which Gemini models your key can use..."
curl -s -H "x-goog-api-key: $KEY" "$BASE/models?pageSize=200" > /tmp/m.json
LIST=$(python3 - <<'PY'
import json
try:
    d = json.load(open("/tmp/m.json"))
except Exception:
    d = {}
if "error" in d:
    print("ERROR:" + d["error"].get("message", "")[:160])
else:
    names = [m["name"].split("/")[-1] for m in d.get("models", []) if "generateContent" in m.get("supportedGenerationMethods", [])]
    bad = ("tts", "image", "live", "audio", "embedding", "robotics", "computer", "vision")
    names = [n for n in names if n.startswith("gemini") and "flash" in n and not any(b in n for b in bad)]
    names.sort(key=lambda n: ("lite" in n, "preview" in n or "exp" in n, n))
    print("\n".join(names))
PY
)
if [ "${LIST#ERROR:}" != "$LIST" ]; then
  echo "The key was rejected: ${LIST#ERROR:}"
  echo "=> The key is wrong or was copied badly. Create a new key at aistudio.google.com, save it again as gemini.key, copy it to the VM, and run sna2_agent.sh again."
  exit 1
fi

FOUND=""
for m in "$CUR" gemini-flash-latest gemini-2.5-flash gemini-2.0-flash $LIST; do
  [ -z "$m" ] && continue
  code=$(test_model "$m")
  echo "model $m -> HTTP $code $( [ "$code" != 200 ] && errmsg )"
  if [ "$code" = 200 ]; then FOUND="$m"; break; fi
done

if [ -z "$FOUND" ]; then
  echo "No model worked with this key. Send me a screenshot of the lines above."
  exit 1
fi
if [ "$FOUND" != "$CUR" ]; then
  sudo sed -i "s/^GEMINI_MODEL=.*/GEMINI_MODEL=$FOUND/" "$ENVF"
fi
sudo systemctl restart agentapp
KEY=""
sleep 3
echo "Using model: $FOUND"
read -r -p "Press Enter to continue to the screenshots..." _
clear

echo "=== PART 1: PostgreSQL database and restricted user ==="
run "sudo -u postgres psql -c '\\du agentuser'"
run "sudo -u postgres psql -c '\\l agentdb'"
run "sudo -u postgres psql -d agentdb -c '\\dt'"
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

echo "Repair finished."

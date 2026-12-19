#!/usr/bin/env bash
# Makes the agent more reliable when Google's free tier is busy:
#  1) the app retries up to 3 times on 429/500/503 or timeouts
#  2) Nginx waits longer for the answer
#  3) picks the fastest working Gemini model for your key
# The API key is read from the protected env file and never printed.

cd /tmp
export PAGER=cat
ENVF=/opt/agentapp/agent.env
BASE=https://generativelanguage.googleapis.com/v1beta
sudo -v || exit 1

echo "Step 1/4: adding retry logic to the app..."
sudo python3 - <<'PY'
p = "/opt/agentapp/app/app.py"
s = open(p).read()
old = '''    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)'''
new = '''    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 503) or attempt == 2:
                raise
        except (TimeoutError, OSError):
            if attempt == 2:
                raise
        time.sleep(2)'''
if "for attempt in range(3)" in s:
    print("  already patched")
elif old in s:
    open(p, "w").write(s.replace(old, new)); print("  patched")
else:
    print("  could not find the code to patch"); raise SystemExit(1)
PY

echo "Step 2/4: giving Nginx more time to wait..."
sudo sed -i 's/proxy_read_timeout .*/proxy_read_timeout 180s;/' /etc/nginx/sites-available/agentapp
sudo nginx -t >/dev/null 2>&1 && sudo systemctl reload nginx

echo "Step 3/4: testing which model answers fastest (about 30 seconds)..."
KEY=$(sudo grep '^GEMINI_API_KEY=' "$ENVF" | cut -d= -f2-)
CUR=$(sudo grep '^GEMINI_MODEL=' "$ENVF" | cut -d= -f2-)
BEST=""; BESTT=999
for m in gemini-3.5-flash-lite gemini-flash-lite-latest "$CUR" gemini-flash-latest gemini-3.5-flash; do
  [ -z "$m" ] && continue
  out=$(curl -s -m 30 -o /dev/null -w '%{http_code} %{time_total}' -H "Content-Type: application/json" -H "x-goog-api-key: $KEY" \
        -d '{"contents":[{"parts":[{"text":"Say OK"}]}]}' "$BASE/models/$m:generateContent")
  code=${out% *}; t=${out#* }
  echo "  $m -> HTTP $code in ${t}s"
  if [ "$code" = 200 ] && awk "BEGIN{exit !($t < $BESTT)}"; then BEST=$m; BESTT=$t; fi
done
KEY=""
if [ -n "$BEST" ]; then
  sudo sed -i "s/^GEMINI_MODEL=.*/GEMINI_MODEL=$BEST/" "$ENVF"
  echo "  Using model: $BEST"
else
  echo "  No model answered right now (Google is busy). Keeping $CUR. Try again in a few minutes."
fi

echo "Step 4/4: restarting the app and testing it..."
sudo systemctl restart agentapp
sleep 3
for i in 1 2 3; do
  R=$(curl -s -m 170 -X POST http://localhost:8090/api/agent -H 'Content-Type: application/json' -d '{"instruction": "What is 99 * 12?"}')
  echo "$R" | grep -q '"status": "ok"' && break
  echo "  attempt $i did not succeed, trying again..."; sleep 5
done
echo
echo "$R" | python3 -m json.tool
echo
echo "Done. Now refresh the web page and try again."

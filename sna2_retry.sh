#!/usr/bin/env bash
# Retake agent task 1 (calculator tool). Retries if Gemini is busy.

pause() { echo; echo ">>> TAKE SCREENSHOT NOW"; read -r -p "Press Enter when done..." _; clear; }
cd /tmp
export PAGER=cat
sudo -v || exit 1

echo "Please wait: asking the agent (it retries if Gemini is busy)..."
R=""
for i in 1 2 3 4 5; do
  R=$(curl -s -m 100 -X POST http://localhost:8090/api/agent -H 'Content-Type: application/json' -d '{"instruction": "What is 1234 * 5678?"}')
  echo "$R" | grep -q '"status": "ok"' && break
  echo "Attempt $i did not succeed (Gemini busy or slow). Trying again..."
  sleep 5
done
clear

echo "=== PART 3: Agent task 1 (calculator tool) ==="
echo "\$ curl -s -X POST http://localhost:8090/api/agent -H 'Content-Type: application/json' -d '{\"instruction\": \"What is 1234 * 5678?\"}' | python3 -m json.tool"
echo "$R" | python3 -m json.tool
pause

echo "=== PART 5: Agent history stored in PostgreSQL ==="
echo "\$ sudo -u postgres psql -d agentdb -c \"SELECT id, left(user_prompt,45) AS request, left(final_answer,45) AS answer, status FROM agent_requests ORDER BY id DESC LIMIT 5\""
sudo -u postgres psql -d agentdb -c "SELECT id, left(user_prompt,45) AS request, left(final_answer,45) AS answer, status FROM agent_requests ORDER BY id DESC LIMIT 5"
pause

echo "Done."

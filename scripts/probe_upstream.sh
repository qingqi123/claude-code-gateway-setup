#!/usr/bin/env bash
# 探测上游支持哪种协议、可用模型 id 是哪些。
# 用法: probe_upstream.sh <base_url> <api_key>
#   base_url 可写成 https://host、https://host/v1 或 https://host/v1/chat/completions
set -uo pipefail

RAW="${1:-}"
KEY="${2:-}"
if [ -z "$RAW" ] || [ -z "$KEY" ]; then
  echo "用法: $0 <base_url> <api_key>" >&2
  exit 2
fi

# 归一到 https://host/v1
BASE="${RAW%%/chat/completions}"
BASE="${BASE%%/messages}"
BASE="${BASE%/}"
case "$BASE" in
  */v1) ;;
  *) BASE="$BASE/v1" ;;
esac
HOST="${BASE%/v1}"

echo "== 归一化端点: $BASE"
echo

echo "== [1/3] GET $BASE/models"
MODELS_JSON="$(curl -sS --max-time 30 "$BASE/models" -H "Authorization: Bearer $KEY" 2>&1)"
echo "$MODELS_JSON" | head -c 1200
echo

echo "== [2/3] POST $BASE/chat/completions  (OpenAI 协议)"
curl -sS --max-time 60 -o /tmp/.probe_openai.json -w "http_code=%{http_code}\n" \
  -X POST "$BASE/chat/completions" \
  -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
  -d '{"model":"__probe__","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}' 2>&1
head -c 400 /tmp/.probe_openai.json 2>/dev/null; echo

echo "== [3/3] POST $HOST/v1/messages  (Anthropic 协议)"
curl -sS --max-time 60 -o /tmp/.probe_anthropic.json -w "http_code=%{http_code}\n" \
  -X POST "$HOST/v1/messages" \
  -H "x-api-key: $KEY" -H "anthropic-version: 2023-06-01" -H "content-type: application/json" \
  -d '{"model":"__probe__","max_tokens":8,"messages":[{"role":"user","content":"hi"}]}' 2>&1
head -c 400 /tmp/.probe_anthropic.json 2>/dev/null; echo
rm -f /tmp/.probe_openai.json /tmp/.probe_anthropic.json

cat <<'EOF'

== 判定
- /models 返回 data[].id，就把真实 id 原样填进 --model，不要自己拼写。
- 若 /messages 返回的是「模型不存在」这类业务错误（而非 404 Not Found / 无效路由），
  说明上游同时提供 Anthropic 协议，ANTHROPIC_BASE_URL 可直接指向它，不需要 ccr。
- 若 /messages 返回 404 / 路由不存在，只能走 OpenAI 协议，必须用 claude-code-router 转换。
EOF
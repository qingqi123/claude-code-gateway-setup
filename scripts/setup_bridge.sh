#!/usr/bin/env bash
# 安装 Claude Code 并接入模型网关：自动判断直连还是过 claude-code-router。
# 用法:
#   setup_bridge.sh --base-url <URL> --model <id> [--mode auto|direct|router] [--provider 名称] [--key KEY] [--skip-install]
#   --base-url 可写 https://host、https://host/v1 或 https://host/v1/chat/completions
set -uo pipefail

BASE_URL=""; MODEL=""; PROVIDER="custom"; KEY=""; MODE="auto"; SKIP_INSTALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --base-url) BASE_URL="${2:-}"; shift 2 ;;
    --model)    MODEL="${2:-}";    shift 2 ;;
    --mode)     MODE="${2:-auto}"; shift 2 ;;
    --provider) PROVIDER="${2:-}"; shift 2 ;;
    --key)      KEY="${2:-}";      shift 2 ;;
    --skip-install) SKIP_INSTALL=1; shift ;;
    -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done
[ -n "$BASE_URL" ] && [ -n "$MODEL" ] || { echo "必须提供 --base-url 和 --model" >&2; exit 2; }

if [ -z "$KEY" ]; then
  printf '上游 API Key: '
  stty -echo 2>/dev/null; read -r KEY; stty echo 2>/dev/null; echo
fi
[ -n "$KEY" ] || { echo "没有 key，退出" >&2; exit 2; }

command -v node >/dev/null || { echo "缺 node，先装 Node.js（nodejs.org 的 pkg/msi）" >&2; exit 1; }
command -v npm  >/dev/null || { echo "缺 npm" >&2; exit 1; }

# 归一到 https://host（Claude Code 会自动拼 /v1/messages）
BASE="${BASE_URL%%/chat/completions}"
BASE="${BASE%%/messages}"
BASE="${BASE%/}"
BASE="${BASE%/v1}"
HOST_BASE="$BASE"

echo "== 探测上游是否原生支持 Anthropic 协议"
CODE="$(curl -sS --max-time 60 -o /tmp/.claude_probe_messages.json -w '%{http_code}' \
  -X POST "$HOST_BASE/v1/messages" \
  -H "x-api-key: $KEY" -H "anthropic-version: 2023-06-01" -H "content-type: application/json" \
  -d "{\"model\":\"$MODEL\",\"max_tokens\":16,\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}" 2>/dev/null)"

if [ "$MODE" = "auto" ]; then
  if [ "$CODE" = "404" ] || [ "$CODE" = "000" ]; then MODE="router"; else MODE="direct"; fi
fi
echo "   HTTP $CODE → 采用模式: $MODE"
if [ "$MODE" = "direct" ] && [ "$CODE" != "200" ]; then
  echo "   注意：直连探测未返回 200，先看响应再决定是否继续："
  head -c 300 /tmp/.claude_probe_messages.json; echo
fi
rm -f /tmp/.claude_probe_messages.json

PREFIX="$HOME/.npm-global"
LOCAL_TOKEN="local-ccr-key"
case "$(uname -s)" in
  Darwin) RC="$HOME/.zprofile" ;;
  *)      RC="$HOME/.bashrc" ;;
esac

if [ "$SKIP_INSTALL" -eq 0 ]; then
  echo "== 安装 Claude Code 到 $PREFIX"
  mkdir -p "$PREFIX"
  npm install -g --prefix "$PREFIX" @anthropic-ai/claude-code || exit 1
  if [ "$MODE" = "router" ]; then
    echo "== 安装 claude-code-router@1.0.73（3.x 无 config.json，必须锁这个版本）"
    npm install -g --prefix "$PREFIX" @musistudio/claude-code-router@1.0.73 || exit 1
  fi
fi

if ! grep -qs "$PREFIX/bin" "$RC" 2>/dev/null; then
  printf '\nexport PATH="%s/bin:$PATH"\n' "$PREFIX" >> "$RC"
  echo "== 已把 $PREFIX/bin 写入 $RC"
fi
export PATH="$PREFIX/bin:$PATH"

MODE="$MODE" HOST_BASE="$HOST_BASE" MODEL="$MODEL" PROVIDER="$PROVIDER" KEY="$KEY" LOCAL_TOKEN="$LOCAL_TOKEN" node <<'EOF'
const fs = require('fs'), os = require('os'), path = require('path');
const { MODE, HOST_BASE, MODEL, PROVIDER, KEY, LOCAL_TOKEN } = process.env;

const claudeDir = path.join(os.homedir(), '.claude');
fs.mkdirSync(claudeDir, { recursive: true });

const settingsPath = path.join(claudeDir, 'settings.json');
let settings = {};
try { settings = JSON.parse(fs.readFileSync(settingsPath, 'utf8')); } catch (e) {}

settings.model = MODEL;
if (MODE === 'direct') {
  settings.env = Object.assign({}, settings.env, {
    ANTHROPIC_BASE_URL: HOST_BASE,
    ANTHROPIC_AUTH_TOKEN: KEY,
    ANTHROPIC_MODEL: MODEL,
    ANTHROPIC_SMALL_FAST_MODEL: MODEL
  });
} else {
  const ccrDir = path.join(os.homedir(), '.claude-code-router');
  fs.mkdirSync(ccrDir, { recursive: true });
  const route = PROVIDER + ',' + MODEL;
  const ccr = {
    LOG: true,
    API_TIMEOUT_MS: 600000,
    HOST: '127.0.0.1',
    APIKEY: LOCAL_TOKEN,
    Providers: [{
      name: PROVIDER,
      api_base_url: HOST_BASE + '/v1/chat/completions',
      api_key: KEY,
      models: [MODEL],
      transformer: { use: [['maxtoken', { max_tokens: 65536 }]] }
    }],
    Router: { default: route, background: route, think: route, longContext: route, longContextThreshold: 60000 }
  };
  fs.writeFileSync(path.join(ccrDir, 'config.json'), JSON.stringify(ccr, null, 2), { mode: 0o600 });
  settings.env = Object.assign({}, settings.env, {
    ANTHROPIC_BASE_URL: 'http://127.0.0.1:3456',
    ANTHROPIC_AUTH_TOKEN: LOCAL_TOKEN,
    ANTHROPIC_MODEL: MODEL,
    ANTHROPIC_SMALL_FAST_MODEL: MODEL
  });
  console.log('   路由器配置: ' + path.join(ccrDir, 'config.json') + ' (含上游 key)');
}
if (!settings.permissions) {
  settings.permissions = { deny: ['Read(./.env)', 'Read(./.env.*)', 'Read(./**/*.pem)'] };
}
fs.writeFileSync(settingsPath, JSON.stringify(settings, null, 2), { mode: 0o600 });
console.log('   客户端配置: ' + settingsPath);
EOF
[ $? -eq 0 ] || exit 1
chmod 600 "$HOME/.claude/settings.json" 2>/dev/null
[ "$MODE" = "router" ] && chmod 600 "$HOME/.claude-code-router/config.json" 2>/dev/null

if [ "$MODE" = "router" ]; then
  echo "== 启动网关"
  ccr restart >/dev/null 2>&1 || ccr start >/dev/null 2>&1
  sleep 3
  ccr status 2>&1 | head -6
fi

echo "== 自检 1/2：对话"
claude -p "只回复三个字：链路通" --output-format text < /dev/null 2>&1 | tail -3

echo "== 自检 2/2：工具调用"
TMPD="$(mktemp -d)"; echo "probe-ok" > "$TMPD/probe.txt"
( cd "$TMPD" && claude -p "用 Bash 执行 cat probe.txt，然后只回答文件内容" --allowedTools "Bash(cat:*)" --output-format text < /dev/null 2>&1 | tail -3 )
rm -rf "$TMPD"

echo
if [ "$MODE" = "router" ]; then
  echo "完成（router 模式）。日常：ccr start 然后 claude；关闭网关 ccr stop。"
else
  echo "完成（direct 模式，无中间层）。直接 claude 即可。"
fi
#!/bin/bash
# Owner-run only: use an existing local Apple Development certificate.
set -euo pipefail
unset DEEPSEEK_API_KEY CLOUDFLARE_API_TOKEN CLOUDFLARE_API_KEY CF_API_TOKEN CF_API_KEY
app_dir="$(cd "$(dirname "$0")/.." && pwd)"
config="$app_dir/Config/Local.xcconfig"
subject=$(/usr/bin/security find-certificate -c "Apple Development" -p 2>/dev/null | /usr/bin/openssl x509 -noout -subject 2>/dev/null) || {
  echo '未找到本机 Apple Development 证书。请在 Xcode → Settings → Accounts 添加 Apple ID，选择 Personal Team → Manage Certificates 创建证书，再重试。' >&2
  exit 1
}
team=$(printf '%s' "$subject" | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')
if [[ -z "$team" ]]; then
  echo '无法读取签名团队标识；请在 Xcode 检查证书。未输出证书或身份信息。' >&2; exit 1
fi
# Preserve unrelated settings (including the optional public proxy URL).
python3 - "$config" "$team" <<'PY'
from pathlib import Path
import re,shutil,sys
path=Path(sys.argv[1]);team=sys.argv[2]
content=path.read_text() if path.exists() else ''
if path.exists():shutil.copy2(path,path.with_suffix(path.suffix+'.bak'))
keys={'DEVELOPMENT_TEAM':team,'CODE_SIGN_STYLE':'Manual','CODE_SIGN_IDENTITY':'Apple Development'}
lines=[line for line in content.splitlines() if not any(re.match(r'\s*'+key+r'\s*=',line) for key in keys)]
path.write_text('\n'.join(lines+['%s = %s'%item for item in keys.items()])+'\n')
PY
echo '已更新被忽略的本机签名配置并保留其他设置；未输出团队标识。'

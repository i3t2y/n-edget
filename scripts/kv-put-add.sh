#!/usr/bin/env bash
# 把优选源抓取结果写入 Cloudflare Workers KV 的 ADD.txt
#
# 用法：
#   SRC=https://bestcf.pages.dev/domain/mini.txt \
#   CF_ACCOUNT_ID=xxx CF_API_TOKEN=yyy KV_NAMESPACE_ID=zzz \
#   scripts/kv-put-add.sh
#
# SRC 也可以指向本仓库 presets/ 里的任一清单文件（会把 URL 里的 #备注 拆掉再逐个抓取并合并），
# 也可以是一份已经是 "IP:端口#备注" 的本地文件。

set -euo pipefail

SRC="${SRC:-presets/preferred-sources.txt}"

: "${CF_ACCOUNT_ID:?需要 CF_ACCOUNT_ID}"
: "${CF_API_TOKEN:?需要 CF_API_TOKEN}"
: "${KV_NAMESPACE_ID:?需要 KV_NAMESPACE_ID}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
OUT="${TMP_DIR}/ADD.txt"
: >"$OUT"

append_url() {
  local url="$1" note="$2" body ok=0 rc=0
  for attempt in 1 2 3; do
    if body="$(curl -sSL --max-time 15 --retry 1 "$url")" && [ -n "$body" ]; then ok=1; break; fi
    sleep "$attempt"
  done
  if [ "$ok" -ne 1 ]; then
    echo "  ! 抓取失败，已跳过: $url" >&2
    return 1
  fi
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    [[ "$line" == \#* ]] && continue
    if [ -n "$note" ] && [[ "$line" != *#* ]]; then
      printf '%s#%s\n' "$line" "$note"
    else
      printf '%s\n' "$line"
    fi
  done <<<"$body" >>"$OUT"
  rc=0
  echo "  + $(printf '%s' "$body" | grep -c .) 行  <= $url"
  return 0
}

echo "源: ${SRC}"

if [[ "$SRC" == http* ]]; then
  note="${SRC#*#}"; [[ "$note" == "$SRC" ]] && note=""
  append_url "${SRC%%#*}" "$note" || true
else
  [ -f "$SRC" ] || { echo "找不到源文件: $SRC" >&2; exit 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    line="$(printf '%s' "$line" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    [ -n "$line" ] || continue
    if [[ "$line" == http* ]]; then
      url="${line%%#*}"
      note=""
      [[ "$line" == *#* ]] && note="${line#*#}"
      append_url "$url" "$note" || true
    else
      printf '%s\n' "$line" >>"$OUT"
    fi
  done <"$SRC"
fi

TOTAL="$(grep -c . "$OUT" || true)"
if [ "${TOTAL:-0}" -eq 0 ]; then
  echo "没有抓到任何有效条目，放弃写入（避免把 KV 里的 ADD.txt 清空）" >&2
  exit 1
fi

CODE="$(curl -sS -o "${TMP_DIR}/resp.json" -w '%{http_code}' -X PUT \
  "https://api.cloudflare.com/client/v4/accounts/${CF_ACCOUNT_ID}/storage/kv/namespaces/${KV_NAMESPACE_ID}/values/ADD.txt" \
  -H "Authorization: Bearer ${CF_API_TOKEN}" \
  -H "Content-Type: text/plain" \
  --data-binary "@${OUT}")"

if [ "$CODE" != "200" ]; then
  echo "KV 写入失败 HTTP ${CODE}" >&2
  cat "${TMP_DIR}/resp.json" >&2
  exit 1
fi

echo "已写入 KV ADD.txt：${TOTAL} 行"

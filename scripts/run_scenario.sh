#!/usr/bin/env bash
# 端到端演示：
#   1. 首次导入样例
#   2. 先核对 B 线（B late，旧时刻下可接），再发布 A 线（交错发布）
#   3. 发布 B 线 -> 按 v2 已生效版本复核，断接退回，原时刻/接驳班次继续供应
#      批次详情的差异以“参照 v2 已生效班次”为准，不把 A 线造成的等待变化算到 B 线
#   4. 另传一个断接 B 批次（broken）演示上传即退回
#   5. 无关线路 E 并行发布，演示不相关线路互不影响
#   6. 数据自检
set -euo pipefail
cd "$(dirname "$0")/.."
BASE=${BASE:-http://127.0.0.1:8000}
JAR=$(mktemp)
OUT=$(mktemp -d)
trap 'rm -f "$JAR"; rm -rf "$OUT"' EXIT

token() {
  # /verify has exactly one CSRF form; fetch it whole so the session cookie is
  # fully written (piping into head can SIGPIPE curl before -c saves the jar).
  curl -sS -b "$JAR" -c "$JAR" "$BASE/verify" \
    | grep -o 'name="csrf_token" value="[^"]*"' | sed 's/.*value="//;s/"//'
}

get() { # path -> body file
  curl -sS -b "$JAR" -c "$JAR" "$BASE$1"
}
post() { # label path  (form fields via remaining args as -F/-d tokens)
  local label=$1 path=$2; shift 2
  curl -sS -b "$JAR" -c "$JAR" "$@" -o /dev/null -w "%{http_code}" "$BASE$path" \
    | sed "s/^/$label: /"
}

curl -sS -c "$JAR" -o /dev/null "$BASE/"
post "首次导入样例"        /import/sample -d "csrf_token=$(token)"
post "上传 B（先核对）"     /upload -F "csrf_token=$(token)" -F 'label=B 线换表（先核对）' \
     -F 'routes=B' -F "file=@samples/stop_times_v2_b_late.csv"
post "上传 A"             /upload -F "csrf_token=$(token)" -F 'label=A 线换表' \
     -F 'routes=A' -F "file=@samples/stop_times_v2_a.csv"
post "上传 B（断接样例）"   /upload -F "csrf_token=$(token)" -F 'label=B 线断接' \
     -F 'routes=B' -F "file=@samples/stop_times_v2_broken.csv"
post "上传 E（无关线路）"   /upload -F "csrf_token=$(token)" -F 'label=E 线换表' \
     -F 'routes=E' -F "file=@samples/stop_times_v2_b.csv"

# 批次号：初始=1，B late=2，A=3，B broken=4，E=5
post "发布批次 3 (A)"      /batches/3/publish -d "csrf_token=$(token)"
post "发布批次 2 (B，复核退回)" /batches/2/publish -d "csrf_token=$(token)"
post "发布批次 5 (E，并行)" /batches/5/publish -d "csrf_token=$(token)"

echo "--- 批次 2 详情（断接退回，差异须标注参照版本）---"
get /batches/2 > "$OUT/b2.html"
grep -o '已退回' "$OUT/b2.html" | head -1 | sed 's/^/状态: /'
grep -o '较参照版本 v[0-9]* 的已生效班次' "$OUT/b2.html" | sort -u | sed 's/^/差异参照: /'
# A 线把 A2 的等待从 15 分改成 10 分；B 线退回差异不得再出现“等 15 分”
if grep -q '等 15 分' "$OUT/b2.html"; then
  echo "异常：B 线批次仍把 A 线造成的等待变化算入（出现 等 15 分）" >&2
  exit 1
else
  echo "正确：B 线差异未包含 A 线造成的等待变化（无 等 15 分）"
fi
grep -o '生效前复核失败（按 v[0-9]* 已生效数据复核）' "$OUT/b2.html" | head -1 | sed 's/^/退回说明: /'

echo "--- 批次 3 详情（A 已生效，按发布前 v1 对照，列出等待变化）---"
get /batches/3 > "$OUT/b3.html"
grep -o '较参照版本 v[0-9]* 的已生效班次' "$OUT/b3.html" | sort -u | sed 's/^/差异参照: /'
grep -o '− B1 24:05（等 7 分）' "$OUT/b3.html" | head -1 | sed 's/^/减少: /'
grep -o '+ B1 24:05（等 10 分）' "$OUT/b3.html" | head -1 | sed 's/^/增加: /'

echo "--- 数据自检 ---"
# POST /verify redirects (302) and the flash lives on the followed page.
curl -sS -b "$JAR" -c "$JAR" -L -d "csrf_token=$(token)" "$BASE/verify" > "$OUT/verify.html"
grep -q '自检通过' "$OUT/verify.html" && echo "自检结论：通过，存储接驳班次与当前时刻一致"
grep -q '全部一致' "$OUT/verify.html" && echo "一致性：全部一致"

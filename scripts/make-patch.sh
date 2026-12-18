#!/usr/bin/env bash
#
# 產生 php74-apache-patched-v1/patches/ 用的修補檔：php-7.4.33 tag 到 Remi Collet 安全移植分支指定 commit 的完整差異。
# 用法：scripts/make-patch.sh <commit>
# 上游有新的安全修補時：用新 commit 重跑 → 更新 Dockerfile 開頭說明與 php.patched.source label → push 觸發 CI 重新編譯與測試。
#
# 1. 只抓 blob-less 歷史（php-src 完整 clone 數 GB，diff 時才按需下載內容）。
# 2. 排除二進位檔：Dockerfile 用 GNU patch 套用，它不支援 git binary patch；目前只有測試資料檔（.tar/.data），不影響編譯結果。
#    這些檔案另外匯出到 tests/binary-fixtures/，資安測試時再放進測試樹（見 tests/Dockerfile）。
# 3. --no-renames：GNU patch 對 rename 的支援依版本而異，改成刪除 + 新增最保險。
# 4. 修補檔內有 CR 就失敗：.gitattributes 對 php74-apache-patched-v1/** 強制 LF，CR 會在 commit 時被轉掉，造成 hunk 對不上。
set -euo pipefail

commit="${1:?用法：$0 <commit>}"
base_tag="php-7.4.33"
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
out_dir="$repo_root/php74-apache-patched-v1/patches"
fixtures_dir="$repo_root/tests/binary-fixtures"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

git -C "$work" init -q
git -C "$work" remote add remi https://github.com/remicollet/php-src-security.git
git -C "$work" remote add php https://github.com/php/php-src.git
git -C "$work" fetch -q --filter=blob:none remi PHP-7.4-security-backports
git -C "$work" fetch -q --filter=blob:none --no-tags php "refs/tags/$base_tag:refs/tags/$base_tag"

git -C "$work" merge-base --is-ancestor "$base_tag" "$commit" \
	|| { echo "錯誤：$commit 不是基於 $base_tag" >&2; exit 1; }

short="$(git -C "$work" rev-parse --short=8 "$commit")"
mapfile -t binary_excludes < <(git -C "$work" diff --numstat "$base_tag" "$commit" | awk '$1 == "-" { print ":!" $3 }')

rm -f "$out_dir"/*.patch
out="$out_dir/php-src-security-$short.patch"
git -C "$work" diff --no-renames --full-index "$base_tag" "$commit" -- . "${binary_excludes[@]}" > "$out"

if grep -q $'\r' "$out"; then
	echo "錯誤：修補檔含 CR，需先調整 .gitattributes（例如對 *.patch 設 -text）" >&2
	exit 1
fi

rm -rf "$fixtures_dir"
for exclude in "${binary_excludes[@]}"; do
	path="${exclude#:!}"
	mkdir -p "$fixtures_dir/$(dirname "$path")"
	git -C "$work" show "$commit:$path" > "$fixtures_dir/$path"
done

echo "已產生 $out（$(grep -c '^diff --git' "$out") 個檔案）"
echo "排除的二進位檔：${binary_excludes[*]:-無}"

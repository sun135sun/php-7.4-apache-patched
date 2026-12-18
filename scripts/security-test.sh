#!/usr/bin/env bash
#
# 在容器內跑修補檔新增 / 修改的 .phpt（資安測試）。
# 用法：scripts/security-test.sh <受測映像> [<提供測試檔的修補版映像>] [<報告輸出目錄>]
#   修補版：  scripts/security-test.sh php:test
#   對照組：  scripts/security-test.sh php:7.4-apache php:test   （官方未修補版，預期大量失敗）
#
# 1. 用 tests/Dockerfile 在受測映像上裝擴充套件、放入修補後的測試檔。
# 2. 起 MySQL 8.0 與 PostgreSQL 當測試伺服器（gb18030 SQL 注入、pgsql 跳脫等修補要連線才測得到）。
# 3. 以 www-data 執行 run-tests.php：apache2handler 測試拒絕以 root 執行（mod_php 情境）。
# 4. 結束碼：有 FAIL / BORK / LEAK 就回 1；SKIP 需要另外看報告確認原因。
set -euo pipefail

image="${1:?用法：$0 <受測映像> [<修補版映像>] [<報告輸出目錄>]}"
source_image="${2:-$1}"
out_dir="${3:-.}"
# Windows Git Bash 要搭配 MSYS_NO_PATHCONV=1 執行（否則 -e 裡的 /usr/... 會被改寫），此時 /d/... 路徑 docker 看不懂，
# 改用 pwd -W 取得 D:/... 形式；Linux 沒有 -W 就用一般 pwd
repo_root="$(cd "$(dirname "$0")/.." && { pwd -W 2>/dev/null || pwd; })"
name="php74-sectest-$$"
test_image="php74-security-test:$(printf '%s' "$image" | tr -c 'a-zA-Z0-9_.-' '-')"
log="$out_dir/security-test-$(printf '%s' "$image" | tr -c 'a-zA-Z0-9_.-' '-').log"

cleanup() {
	docker rm -f "$name-mysql" "$name-pgsql" > /dev/null 2>&1 || true
	docker network rm "$name" > /dev/null 2>&1 || true
}
trap cleanup EXIT

# 指定與 docker context 同名的 builder（docker driver）：CI 的 setup-buildx-action 會把預設 builder 換成
# docker-container driver，它看不到本機剛 load 的受測映像，FROM 會改去 Docker Hub 拉而失敗
docker buildx build --builder "$(docker context show)" --load -f "$repo_root/tests/Dockerfile" \
	--build-arg BASE="$image" --build-arg SOURCE="$source_image" \
	-t "$test_image" "$repo_root"

docker network create "$name" > /dev/null
# mysql_native_password：避免 caching_sha2_password 在非 TLS 連線下需要 RSA 金鑰交換，讓連線失敗被誤判成 SKIP
docker run -d --name "$name-mysql" --network "$name" --network-alias mysql \
	-e MYSQL_ROOT_PASSWORD=test -e MYSQL_DATABASE=test \
	mysql:8.0 --default-authentication-plugin=mysql_native_password > /dev/null
docker run -d --name "$name-pgsql" --network "$name" --network-alias pgsql \
	-e POSTGRES_PASSWORD=test -e POSTGRES_DB=test \
	postgres:16 > /dev/null

# 用 TCP 檢查：兩個映像初始化時都會先起一個只聽 socket 的暫時伺服器，用 socket 檢查會在正式啟動前就誤判為就緒
for i in $(seq 1 90); do
	if docker exec "$name-mysql" mysql -h127.0.0.1 -uroot -ptest -e 'SELECT 1' > /dev/null 2>&1 \
		&& docker exec "$name-pgsql" pg_isready -h 127.0.0.1 -U postgres > /dev/null 2>&1; then
		break
	fi
	[ "$i" = 90 ] && { echo "錯誤：資料庫 180 秒內沒有就緒" >&2; exit 1; }
	sleep 2
done

docker run --rm --network "$name" \
	-e NO_INTERACTION=1 \
	-e TEST_PHP_EXECUTABLE=/usr/local/bin/php \
	-e TEST_APACHE_HTTPD=/usr/sbin/apache2 \
	-e TEST_APACHE_MODULE=/usr/lib/apache2/modules/libphp7.so \
	-e TEST_APACHE_MODULE_DIR=/usr/lib/apache2/modules \
	-e MYSQL_TEST_HOST=mysql -e MYSQL_TEST_USER=root -e MYSQL_TEST_PASSWD=test -e MYSQL_TEST_DB=test \
	-e PDO_MYSQL_TEST_DSN='mysql:host=mysql;dbname=test' -e PDO_MYSQL_TEST_HOST=mysql \
	-e PDO_MYSQL_TEST_USER=root -e PDO_MYSQL_TEST_PASS=test \
	-e PGSQL_TEST_CONNSTR='host=pgsql dbname=test user=postgres password=test' \
	-e PDO_PGSQL_TEST_DSN='pgsql:host=pgsql;dbname=test;user=postgres;password=test' \
	-e RUN_RESOURCE_HEAVY_TESTS=1 -e SOAP_RUN_RESOURCE_HEAVY_TESTS=1 \
	"$test_image" \
	sh -c '
		# ext/pgsql 的測試依賴 01createdb.phpt 先建表；並行執行時順序不固定，所以先單獨跑
		php run-tests.php -q ext/pgsql/tests/01createdb.phpt > /dev/null
		php run-tests.php -q -j"$(nproc)" $(cat security-tests.txt)' 2>&1 | tee "$log"

echo "報告：$log"
# run-tests.php 7.4 不論結果都回 0，只能從摘要判斷
failed="$(sed -n 's/^Tests failed *: *\([0-9]*\).*/\1/p' "$log")"
borked="$(grep -c '^BORK' "$log" || true)"
leaked="$(sed -n 's/^Tests leaked *: *\([0-9]*\).*/\1/p' "$log")"
[ "${failed:-1}" = 0 ] && [ "$borked" = 0 ] && [ "${leaked:-0}" = 0 ]

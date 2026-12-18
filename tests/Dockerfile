# syntax=docker/dockerfile:1
#
# 資安測試用映像，由 scripts/security-test.sh 建置；build context 是 repo 根目錄。
# BASE   = 受測映像（修補版，或當對照組的官方 php:7.4-apache）
# SOURCE = 提供測試檔的修補版映像：測試檔要用修補後的版本，對照組才有意義
#
ARG BASE=php:test
ARG SOURCE=php:test
FROM ${SOURCE} AS source

FROM ${BASE}

# 官方 php:7.4-apache 的 apt 來源還指向 deb.debian.org，bullseye 已 EOL 會 404（同主 Dockerfile 的說明）
RUN set -eux; \
	rm -f /etc/apt/sources.list.d/*; \
	{ \
		echo 'deb http://archive.debian.org/debian bullseye main'; \
		echo 'deb http://archive.debian.org/debian-security bullseye-security main'; \
	} > /etc/apt/sources.list; \
	echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99archive

# 擴充套件涵蓋修補有動到的部分；pdo_firebird / pdo_dblib 沒有測試伺服器，不裝（正式環境也沒用，q6）。
# 正式環境（下游 Dockerfile，q6）的 gd mysqli pdo_mysql bcmath exif zip、pecl redis-5.3.7、opcache 都包含在內：
# 確認它們能用修補後的原始碼編譯，資安測試也在同樣載入這些擴充的情況下執行。
# pcntl、sockets、zend_test 只有測試用到（測試內 fork 出 HTTP 伺服器、模擬斷線、檢查 libxml 全域狀態），不代表正式環境要裝。
# locale：多位元組 shell 跳脫修補（GHSA-8w5p / GHSA-m3cg）與 escapeshellarg 測試要在這些編碼下執行，沒有就整批 SKIP。
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		libfreetype6-dev libicu-dev libjpeg62-turbo-dev libldap2-dev libpng-dev \
		libpq-dev libxml2-dev libxslt1-dev libzip-dev locales procps; \
	rm -rf /var/lib/apt/lists/*; \
	printf '%s\n' 'en_US.UTF-8 UTF-8' 'zh_CN.GBK GBK' 'zh_CN.GB18030 GB18030' 'ja_JP.EUC-JP EUC-JP' > /etc/locale.gen; \
	locale-gen; \
	docker-php-ext-configure gd --with-freetype --with-jpeg; \
	docker-php-ext-install -j"$(nproc)" bcmath exif gd intl ldap mysqli opcache pcntl pdo_mysql pdo_pgsql pgsql soap sockets xsl zip; \
	pecl install redis-5.3.7; \
	docker-php-ext-enable redis; \
	rm -rf /tmp/pear; \
# zend_test 的 config.m4 沒有設定 libxml，但核心有啟用 libxml（HAVE_LIBXML）會編到相關程式，單獨編譯時要自己補 include 路徑
	CPPFLAGS="$(pkg-config --cflags libxml-2.0)" docker-php-ext-install zend_test

# 測試檔放在獨立目錄並交給 www-data：apache2handler 測試拒絕以 root 執行，run-tests 也要能在測試目錄寫暫存檔
COPY --from=source /usr/src/php.tar.xz /tmp/php-tests.tar.xz
RUN set -eux; \
	mkdir /usr/src/php-tests; \
	tar -xJf /tmp/php-tests.tar.xz -C /usr/src/php-tests --strip-components=1; \
	rm /tmp/php-tests.tar.xz; \
	chown -R www-data:www-data /usr/src/php-tests

# 修補檔排除的二進位測試檔（phar 循環 symlink 等），見 scripts/make-patch.sh
COPY --chown=www-data:www-data tests/binary-fixtures/ /usr/src/php-tests/

# 測試本身的移植缺漏（不是程式問題）：PHP 7.4 的 pdo_mysql 在模擬 prepare 下整數一律以字串回傳（8.1 起才回 int），
# 上游測試的預期值沒有改成 7.4 的行為。跳脫結果（第一行）與查詢結果 0（沒有被注入）仍照常比對。
RUN set -eux; \
	f=/usr/src/php-tests/ext/pdo_mysql/tests/ghsa-2pc2-jj6q-5rph.phpt; \
	grep -qx 'int(0)' "$f"; \
	sed -i 's/^int(0)$/string(1) "0"/' "$f"

# 測試清單 = 修補檔新增 / 修改的 .phpt（刪除的檔案在 diff 裡是 +++ /dev/null，不會被選到）
# 排除項目（測試移植缺漏，無法在 7.4 執行）：
#   Zend/tests/oom_hard_limit_exceeded.phpt、oom_soft_limit_in_callback.phpt 呼叫 zend_test_emalloc() / zend_test_callback()，
#   分支裡的 zend_test 沒有移植這兩個函式；同一組 PHP2Shell OOM 測試的其他項目照常執行。
COPY php74-apache-patched-v1/patches/ /tmp/patches/
RUN set -eux; \
	sed -n 's#^+++ b/\(.*\.phpt\)$#\1#p' /tmp/patches/*.patch | sort -u \
		| grep -vxF -e Zend/tests/oom_hard_limit_exceeded.phpt -e Zend/tests/oom_soft_limit_in_callback.phpt \
		> /usr/src/php-tests/security-tests.txt; \
	rm -rf /tmp/patches; \
	wc -l /usr/src/php-tests/security-tests.txt

WORKDIR /usr/src/php-tests
USER www-data

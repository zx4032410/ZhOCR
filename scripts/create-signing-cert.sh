#!/bin/zsh
# 建立本機自簽的程式碼簽章憑證，放進登入鑰匙圈。只需要跑一次。
#
# 為什麼需要：ad-hoc 簽章每次打包都不一樣，macOS 會把新版當成陌生 App，
# 「螢幕錄製」權限就得重新授權。用固定憑證簽，系統才認得是同一個 App。
#
# 這張憑證只在這台 Mac 上有效，不能拿來發布 App。
# 移除：鑰匙圈存取 › 登入 › 搜尋「ZhOCR Local Signing」→ 刪除憑證與私鑰。
set -euo pipefail

NAME="ZhOCR Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "憑證已存在：$NAME"
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF

# 用系統內建的 LibreSSL（Homebrew 的 OpenSSL 3 產生的 .p12 格式 macOS 讀不了）
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -config "$WORK/cert.conf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

# .p12 只是暫時的打包格式，匯入後就刪掉；密碼隨機產生、不留存
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -passout "pass:$PASS" -out "$WORK/identity.p12"

# -T：預先允許 codesign 使用這把私鑰，打包時才不會每次跳視窗
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null

echo "已建立憑證：$NAME"

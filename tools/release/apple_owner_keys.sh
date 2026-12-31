#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# The owner's part of the Apple signing (PKG-008, PKG-012) as one command:
#   bash tools/release/apple_owner_keys.sh
# It makes the private keys on this Mac, waits for the files the owner downloads
# from Apple, checks each and stores it as a GitHub secret. Nothing secret is
# printed. A step whose secrets are already there is skipped, so it can be
# stopped with Ctrl+C and run again.
set -euo pipefail
umask 077

REPO=${KINOLUNE_REPO:-DenisHumen/kinolune}
DIR=$HOME/kinolune-keys
DOWNLOADS=$HOME/Downloads
OPENSSL=/usr/bin/openssl
CA=https://www.apple.com/certificateauthority
CERTIFICATES=https://developer.apple.com/account/resources/certificates/add
API_KEYS=https://appstoreconnect.apple.com/access/integrations/api

say() { printf '%s\n' "$@"; }
fail() { say "✗ $*" >&2; exit 1; }

# put ENVIRONMENT NAME: the value comes on stdin.
put() { gh secret set "$2" --env "$1" --repo "$REPO" >/dev/null; }

# have ENVIRONMENT NAME...: all these secrets exist.
have() {
  local env=$1 list name
  shift
  list=$(gh secret list --env "$env" --repo "$REPO" 2>/dev/null | cut -f1)
  for name in "$@"; do grep -qx "$name" <<<"$list" || return 1; done
}

public_key() { $OPENSSL x509 -inform "$2" -in "$1" -noout -pubkey 2>/dev/null; }

# certificate NAME KIND ENVIRONMENT PREFIX: key, request, download, .p12, secrets.
certificate() {
  local name=$1 kind=$2 env=$3 prefix=$4 key=$DIR/$1.key request=$DIR/$1.certSigningRequest
  local mine file found='' subject issuer ca password
  say '' "— Сертификат «$kind»"
  if have "$env" "${prefix}_P12" "${prefix}_P12_PASSWORD"; then say '✓ уже есть'; return; fi
  if [ ! -s "$key" ]; then
    $OPENSSL req -new -newkey rsa:2048 -nodes -sha256 -subj "/CN=Kinolune $name" \
      -keyout "$key" -out "$request" 2>/dev/null
  fi
  mine=$($OPENSSL pkey -in "$key" -pubout)
  say "1. На странице Apple выберите «$kind» → Continue."
  say '   Если спросит про Sub-CA, оставьте G2.'
  say "2. Choose File → файл $name.certSigningRequest (открыт в Finder) → Continue."
  say '3. Download. Дальше я сам: жду файл в «Загрузках»…'
  open "$CERTIFICATES"
  open -R "$request"
  while [ -z "$found" ]; do
    sleep 2
    for file in "$DOWNLOADS"/*.cer; do
      [ -e "$file" ] || continue
      if [ "$(public_key "$file" DER)" = "$mine" ]; then found=$file; break; fi
    done
  done
  $OPENSSL x509 -inform DER -in "$found" -out "$DIR/$name.pem"
  subject=$($OPENSSL x509 -in "$DIR/$name.pem" -noout -subject -nameopt sep_multiline,utf8)
  grep -q "CN=$kind: " <<<"$subject" || fail "это другой тип сертификата, нужен «$kind»"
  issuer=$($OPENSSL x509 -in "$DIR/$name.pem" -noout -issuer_hash)
  for ca in AppleWWDRCAG3 DeveloperIDG2CA AppleWWDRCAG2 AppleWWDRCAG4 AppleWWDRCAG5 AppleWWDRCAG6 DeveloperIDCA; do
    curl -fsS -m 30 "$CA/$ca.cer" 2>/dev/null | $OPENSSL x509 -inform DER -out "$DIR/ca.pem" 2>/dev/null || continue
    [ "$($OPENSSL x509 -in "$DIR/ca.pem" -noout -subject_hash)" = "$issuer" ] && break
    rm -f "$DIR/ca.pem"
  done
  [ -s "$DIR/ca.pem" ] || fail 'не нашёл промежуточный сертификат Apple, проверьте интернет и запустите ещё раз'
  password=$($OPENSSL rand -hex 24)
  PASSWORD=$password $OPENSSL pkcs12 -export -inkey "$key" -in "$DIR/$name.pem" -certfile "$DIR/ca.pem" \
    -name "Kinolune $name" -out "$DIR/$name.p12" -passout env:PASSWORD
  base64 -i "$DIR/$name.p12" | put "$env" "${prefix}_P12"
  printf %s "$password" | put "$env" "${prefix}_P12_PASSWORD"
  # The key and the certificate are enough to make it again.
  rm -f "$DIR/ca.pem" "$DIR/$name.p12" "$request"
  say '✓ готово'
}

# answers KEY_FILE KEY_ID ISSUER: what Apple says to this key, as an HTTP code.
answers() {
  local token
  token=$(/usr/bin/python3 -I - "$@" <<'PY'
import base64, json, subprocess, sys, time
file, key, issuer = sys.argv[1:]
b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")
now = int(time.time())
head = b64(json.dumps({"alg": "ES256", "kid": key, "typ": "JWT"}).encode())
body = b64(json.dumps({"iss": issuer, "iat": now, "exp": now + 300, "aud": "appstoreconnect-v1"}).encode())
der = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", file], input=head + b"." + body,
                     capture_output=True, check=True).stdout
# SEQUENCE { INTEGER r, INTEGER s } → r and s of 32 bytes.
r = der[4 : 4 + der[3]]
s = der[6 + der[3] :]
sign = b"".join(int.from_bytes(n, "big").to_bytes(32, "big") for n in (r, s))
print((head + b"." + body + b"." + b64(sign)).decode())
PY
  ) || { echo 000; return; }
  # The token goes through a file handle, not through the list of processes.
  curl -sS -m 30 -o /dev/null -w '%{http_code}' -H @<(printf 'Authorization: Bearer %s\n' "$token") \
    'https://api.appstoreconnect.apple.com/v1/apps?limit=1' 2>/dev/null || true
}

ISSUER=
# api_key NAME ENVIRONMENT KEY ID ISSUER: one key of App Store Connect.
api_key() {
  local name=$1 env=$2 secret=$3 id_secret=$4 issuer_secret=$5 file found='' id code
  say '' "— Ключ «$name»"
  if have "$env" "$secret" "$id_secret" "$issuer_secret"; then say '✓ уже есть'; return; fi
  touch "$DIR/.since"
  say "1. На странице Apple: Ключи команды → «+». Имя $name, доступ Developer → Создать."
  say '2. Загрузить. Жду файл в «Загрузках»…'
  open "$API_KEYS"
  while [ -z "$found" ]; do
    sleep 2
    for file in "$DOWNLOADS"/AuthKey_*.p8; do
      [ -e "$file" ] || continue
      if [ "$file" -nt "$DIR/.since" ] && $OPENSSL pkey -in "$file" -noout 2>/dev/null; then found=$file; break; fi
    done
  done
  id=$(basename "$found" .p8)
  id=${id#AuthKey_}
  id=${id%% *}
  while [ -z "$ISSUER" ]; do
    printf '3. Скопируйте Issuer ID с той же страницы (над списком ключей), вставьте сюда и нажмите Enter: '
    read -r ISSUER
    ISSUER=$(tr -d '[:space:]' <<<"$ISSUER")
    [[ $ISSUER =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]] || { say '   Это не похоже на Issuer ID.'; ISSUER=; }
  done
  for _ in 1 2 3; do
    code=$(answers "$found" "$id" "$ISSUER")
    [ "$code" = 200 ] && break
    sleep 5
  done
  case $code in
    200) ;;
    401) ISSUER=; fail 'Apple не принял ключ: Issuer ID от другой команды или ключ отозван. Запустите ещё раз' ;;
    *) say "   Apple ответил $code, ключ сохраняю без проверки." ;;
  esac
  put "$env" "$secret" <"$found"
  printf %s "$id" | put "$env" "$id_secret"
  printf %s "$ISSUER" | put "$env" "$issuer_secret"
  mv "$found" "$DIR/$name-$id.p8"
  chmod 600 "$DIR/$name-$id.p8"
  say '✓ готово'
}

[ "$(uname)" = Darwin ] || fail 'нужен Mac'
command -v gh >/dev/null || fail 'нужен GitHub CLI: brew install gh'
gh auth status >/dev/null 2>&1 || fail 'войдите в GitHub: gh auth login'
for env in store release; do
  gh api "repos/$REPO/environments/$env" --jq '.protection_rules[].type' 2>/dev/null | grep -qx required_reviewers ||
    fail "у окружения «$env» на GitHub нет Required reviewers (docs/dev/apple-release.md)"
done
mkdir -p "$DIR"
chmod 700 "$DIR"

certificate distribution 'Apple Distribution' store APPLE_DISTRIBUTION
api_key kinolune-testflight store APP_STORE_CONNECT_KEY APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID
certificate developer-id 'Developer ID Application' release APPLE_DEVELOPER_ID
api_key kinolune-notary release APPLE_NOTARY_KEY APPLE_NOTARY_KEY_ID APPLE_NOTARY_ISSUER_ID

rm -f "$DIR/.since"
say '' 'Всё. Ключи лежат в GitHub.' \
  "Папку $DIR сохраните в менеджер паролей и потом удалите с диска."

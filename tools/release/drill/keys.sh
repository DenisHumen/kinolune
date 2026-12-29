#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Runs in a Debian container for key-drill.sh (DOC-009): keys.sh <part>...
# The repository is mounted read-only at /src. Every key is made here.
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get -qq update >/dev/null
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "  ok: $*"; }
refused() { # what, command...
    local what="$1"; shift
    if "$@" >/tmp/refused.log 2>&1; then cat /tmp/refused.log >&2; fail "accepted: $what"; fi
    ok "refused: $what"
}
accepted() {
    local what="$1"; shift
    "$@" >/tmp/accepted.log 2>&1 || { cat /tmp/accepted.log >&2; fail "refused: $what"; }
    ok "accepted: $what"
}
install() {
    apt-get -qq -o Acquire::Retries=5 install -y --no-install-recommends "$@" >/tmp/install.log 2>&1 \
        || { tail -n 5 /tmp/install.log >&2; fail "apt-get install $*"; }
}

# --- minisign key of the app releases (docs/dev/runbooks/keys.md, 1) -------------
release() {
    echo "== release key (minisign)"
    install minisign jq
    local w=/tmp/release; mkdir -p $w/bin $w/repo/{config,tools/release,distro/keys} $w/gh
    cp /src/tools/release/pages_manifests.sh $w/repo/tools/release/
    for k in config old new; do minisign -G -W -p $w/$k.pub -s $w/$k.key >/dev/null; done
    pub() { sed -n 2p "$w/$1.pub"; }
    # What the workflow asks GitHub for: one release, its two files.
    cat >$w/bin/gh <<'GH'
#!/bin/bash
case "$1 $2" in
"release list") echo "app-v9.0.0-alpha.1 true" ;;
"release download") while [ $# -gt 0 ]; do [ "$1" = -D ] && d="$2"; shift; done
    cp /tmp/release/gh/releases.json* "$d/" ;;
esac
GH
    chmod +x $w/bin/gh
    sign_config() { # release key named in the signed config
        jq -n --arg k "$(pub "$1")" '{schema:1,serial:1,updates:{release_public_key:$k}}' >$w/repo/config/remote-config.json
        cp $w/config.pub $w/repo/config/minisign.pub
        minisign -S -s $w/config.key -m $w/repo/config/remote-config.json >/dev/null
    }
    sign_release() {
        jq -n '{tag:"app-v9.0.0-alpha.1"}' >$w/gh/releases.json
        minisign -S -s "$w/$1.key" -m $w/gh/releases.json >/dev/null
    }
    pages() { rm -rf $w/site; PATH="$w/bin:$PATH" bash $w/repo/tools/release/pages_manifests.sh $w/site; }
    client() { minisign -V -P "$(pub "$1")" -m $w/gh/releases.json; }

    sign_config old; sign_release old
    accepted "Pages: config and release with the old key" pages
    sign_config new
    refused "Pages: config names the new key, the newest release is signed with the old one" pages
    sign_release new
    accepted "Pages: the newest release signed again with the new key" pages
    [ -s $w/site/updates/app/beta/releases.json ] || fail "no manifest on Pages"
    accepted "app with the new config" client new
    refused "app that has not fetched the new config yet" client old
    # A config nobody signed with the config key changes nothing.
    minisign -S -s $w/new.key -m $w/repo/config/remote-config.json >/dev/null
    pages >/tmp/pages.log
    grep -q 'does not verify' /tmp/pages.log && [ ! -e $w/site/config/remote-config.json ] || fail "a config with a foreign signature is published"
    ok "refused: config signed with a key other than the config key"
}

# --- GPG key of the APT/DNF repository (2) ------------------------------------------
repo() {
    echo "== repository key (GPG)"
    install gnupg apt-utils
    local w=/tmp/repo; mkdir -p $w/apt/dists/stable/main/binary-amd64
    chmod 755 $w
    for k in old new; do
        mkdir -m 700 $w/$k
        gpg --homedir $w/$k --batch --quiet --passphrase '' --quick-gen-key "drill $k" rsa3072 sign 1d 2>/dev/null
        gpg --homedir $w/$k --batch --armor --export >$w/$k.asc
        gpg --homedir $w/$k --batch --armor --export-secret-keys >$w/$k.secret
    done
    # Two keys in one file: the first one signs (packaging/linux/import-key.sh).
    both() { cat "$w/$1.asc" "$w/$2.asc" >$w/both.asc; }
    import() { # secret, public file
        rm -rf $w/ci
        GNUPGHOME=$w/ci PA_PKG_REPO_GPG_KEY="$(cat "$w/$1.secret")" PA_REPO_KEY="$2" bash /src/packaging/linux/import-key.sh
    }
    accepted "CI: old secret, old public key" import old $w/old.asc
    refused "CI: new secret while the repository has the old public key" import new $w/old.asc
    both old new; accepted "CI step 1: old secret, public file old+new" import old $w/both.asc
    refused "CI step 1: new secret too early" import new $w/both.asc
    both new old; accepted "CI step 2: new secret, public file new+old" import new $w/both.asc

    : >$w/apt/dists/stable/main/binary-amd64/Packages
    publish() { # signing key
        (cd $w/apt/dists/stable && rm -f Release InRelease && apt-ftparchive -o APT::FTPArchive::Release::Suite=stable \
            -o APT::FTPArchive::Release::Architectures=amd64 -o APT::FTPArchive::Release::Components=main release . >/tmp/Release \
            && gpg --homedir "$w/$1" --batch --yes --clearsign -o InRelease /tmp/Release)
        chmod -R a+rX $w/apt
    }
    client() { # public file the installed package has put into the keyring
        gpg --batch --yes --dearmor -o /etc/apt/keyrings/drill.gpg "$1" && chmod 644 /etc/apt/keyrings/drill.gpg
        printf 'Types: deb\nURIs: file:%s/apt\nSuites: stable\nComponents: main\nArchitectures: amd64\nSigned-By: /etc/apt/keyrings/drill.gpg\n' $w \
            >/etc/apt/sources.list.d/drill.sources
        rm -rf $w/lists && mkdir -p $w/lists/partial && chmod -R a+rX $w/lists && chown -R _apt $w/lists/partial
        apt-get update -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/drill.sources -o Dir::Etc::sourceparts=- \
            -o Dir::State::lists=$w/lists \
            -o APT::Update::Error-Mode=any
    }
    mkdir -p /etc/apt/keyrings
    publish old; both old new
    accepted "apt with the old key, repository signed with the old one" client $w/old.asc
    accepted "apt updated in step 1 (both keys), repository signed with the old one" client $w/both.asc
    publish new
    accepted "apt updated in step 1 (both keys), repository signed with the new one" client $w/both.asc
    refused "apt that skipped step 1 (old key only), repository signed with the new one" client $w/old.asc
    rm -f /etc/apt/sources.list.d/drill.sources
}

# --- Android keystore (3) ------------------------------------------------------------
android() {
    echo "== Android signing key"
    install apksigner openjdk-21-jre-headless aapt android-framework-res
    local w=/tmp/android; mkdir -p $w
    cat >$w/AndroidManifest.xml <<'X'
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.example.drill"
  android:versionCode="1" android:versionName="1"><uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
  <application android:hasCode="false"/></manifest>
X
    aapt package -f -M $w/AndroidManifest.xml -I /usr/share/android-framework-res/framework-res.apk -F $w/app.apk >/dev/null
    for k in old new; do
        keytool -genkeypair -keystore $w/$k.p12 -storepass drilldrill -alias k -keyalg RSA -keysize 2048 -validity 30 -dname "CN=$k" 2>/dev/null
    done
    cert() { keytool -list -v -keystore "$w/$1.p12" -storepass drilldrill 2>/dev/null | sed -n 's/.*SHA256: //p' | tr -d ':' | tr 'A-F' 'a-f'; }
    signer() { # api level, apk -> certificate an Android of that level sees
        apksigner verify --print-certs --min-sdk-version "$1" --max-sdk-version "$1" "$2" 2>/dev/null \
            | sed -nE 's/^.*certificate SHA-256 digest: ([0-9a-f]{64})$/\1/p' | sort -u
    }
    apksigner sign --ks $w/old.p12 --ks-pass pass:drilldrill --out $w/v1.apk $w/app.apk
    apksigner sign --ks $w/new.p12 --ks-pass pass:drilldrill --out $w/lost.apk $w/app.apk
    [ "$(signer 34 $w/lost.apk)" != "$(signer 34 $w/v1.apk)" ] || fail "different keys, one certificate"
    ok "without the old key: another certificate, Android refuses the update"
    apksigner rotate --out $w/lineage --old-signer --ks $w/old.p12 --ks-pass pass:drilldrill \
        --new-signer --ks $w/new.p12 --ks-pass pass:drilldrill
    apksigner sign --lineage $w/lineage --rotation-min-sdk-version 28 --ks $w/old.p12 --ks-pass pass:drilldrill \
        --next-signer --ks $w/new.p12 --ks-pass pass:drilldrill --out $w/v2.apk $w/app.apk
    apksigner verify $w/v2.apk || fail "the rotated APK does not verify"
    [ "$(signer 24 $w/v2.apk)" = "$(cert old)" ] || fail "Android 7 does not see the old key"
    ok "rotated APK, Android 7-8.1: still the old certificate"
    [ "$(signer 34 $w/v2.apk)" = "$(cert new)" ] || fail "Android 14 does not see the new key"
    apksigner lineage --in $w/v2.apk --print-certs 2>/dev/null | grep -q "$(cert old)" || fail "no proof of rotation"
    ok "rotated APK, Android 9+: the new certificate with the proof from the old one"
}

# --- MOK: key of our own kernel modules (4) -------------------------------------------
mok() {
    echo "== MOK (kernel modules under Secure Boot)"
    install openssl gcc libc6-dev kmod linux-kbuild-6.12
    local w=/tmp/mok sign; mkdir -p $w
    sign="$(find /usr/lib/linux-kbuild-* -name sign-file | head -n1)"
    [ -x "$sign" ] || fail "no sign-file"
    for k in old new; do
        openssl req -new -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=drill $k/" -outform DER \
            -addext extendedKeyUsage=codeSigning -keyout $w/$k.key -out $w/$k.der 2>/dev/null
    done
    echo 'const char s[] __attribute__((section(".modinfo"),used)) = "license=MPL";' | gcc -c -xc - -o $w/m.ko
    signed_by() { cp $w/m.ko $w/x.ko; "$sign" sha256 "$w/$1.key" "$w/$1.der" $w/x.ko; modinfo -F signer $w/x.ko; }
    [ -z "$(modinfo -F signer $w/m.ko)" ] || fail "an unsigned module has a signer"
    [ "$(signed_by old)" = "drill old" ] || fail "signer of the old key"
    [ "$(signed_by new)" = "drill new" ] || fail "signer of the new key"
    ok "a module says whose key signed it: compare before the image is released"
}

# --- Twitch broke playback (docs/dev/runbooks/twitch-broken.md) ----------------------
twitch() {
    echo "== Twitch incident: canary report -> signed config"
    install minisign jq python3
    local w=/tmp/twitch before draft; mkdir -p $w && cd $w
    jq -n '{schema:1,config_serial:0,failed:1,break_hash:null,checks:[
        {name:"live",operation:"PlaybackAccessToken",status:"fail",code:"gql_hash_invalid",detail:"d",target:"t"}]}' >report.json
    python3 -B /src/tools/ci/twitch_canary_issue.py --dry-run --report report.json \
        --config /src/config/remote-config.json --next /src/tools/remote-config/remote-config.next.json >issue.md \
        || [ $? = 1 ] # 1: the canary is red, as here
    sed -n '/^```json$/,/^```$/p' issue.md | sed '1d;$d' >remote-config.json
    before="$(jq .serial /src/config/remote-config.json)"; draft="$(jq .serial remote-config.json)"
    [ "$draft" -gt "$before" ] || fail "serial $draft is not after $before"
    [ "$(jq -c '[.flags["twitch.gql_playback"], .twitch.player]' remote-config.json)" = '[false,"embed"]' ] \
        || fail "the draft does not switch to the embedded player"
    # Nothing else may change: everybody gets this file.
    diff <(jq -S 'del(.serial,.issued_at,.flags["twitch.gql_playback"],.twitch.player)' /src/config/remote-config.json) \
        <(jq -S 'del(.serial,.issued_at,.flags["twitch.gql_playback"],.twitch.player)' remote-config.json) || fail "the draft changes something else"
    ok "draft from the issue: serial $before -> $draft, embedded player, nothing else changed"
    minisign -G -W -p k.pub -s k.key >/dev/null
    minisign -S -s k.key -m remote-config.json >/dev/null
    accepted "the signed draft" minisign -V -p k.pub -m remote-config.json
    sed -n 3p remote-config.json.minisig | tr '\t' '\n' | grep -qx file:remote-config.json || fail "no file name in the signature"
    sed -i 's/"embed"/"native"/' remote-config.json
    refused "the draft edited after signing" minisign -V -p k.pub -m remote-config.json
}

for part in "$@"; do "$part"; done

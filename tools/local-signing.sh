#!/bin/bash
# One-time opt-in. No change to certificate trust or privacy settings.
set -euo pipefail
umask 077
name="Tern Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
config="$HOME/Library/Application Support/Tern/signing-identity"
fingerprint() {
  security find-certificate -c "$name" -Z "$keychain" | awk '/SHA-1 hash:/{print $3}'
}
if [[ ! -f "$keychain" ]]; then
  echo "No Mac login keychain found." >&2
  exit 1
fi
if [[ -f "$config" ]]; then
  echo "A signing identity is already configured at $config"
  exit 0
fi
if ! security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  cat > "$work/signing.cnf" <<'EOF'
[req]
prompt=no
distinguished_name=dn
x509_extensions=signing
[dn]
CN=Tern Local Signing
[signing]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
  openssl req -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 -config "$work/signing.cnf" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>"$work/generation.log" || {
      cat "$work/generation.log" >&2
      exit 1
    }
  # The temporary archive stays inside a private directory until import.
  archive_password=$(openssl rand -hex 24)
  /usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
    -out "$work/signing.p12" -passout stdin <<< "$archive_password"
  security import "$work/signing.p12" -k "$keychain" -x -P "$archive_password" -T /usr/bin/codesign
fi
id=$(fingerprint)
[[ "$id" =~ ^[[:xdigit:]]{40}$ ]] || { echo "Could not identify the Tern certificate" >&2; exit 1; }
mkdir -p "$(dirname "$config")"
printf '%s\n' "$id" > "$config"
echo "Local signing configured for Tern."

#!/bin/bash
# Makes this Mac trust the certificate behind every *.homecloud.internal service.
# Run it once per Mac. Running it again is safe, and does nothing if all is well.
set -euo pipefail

CA_FILE="$HOME/.homecloud/homecloud-ca.crt"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if [[ "$(uname)" != "Darwin" ]]; then
  echo "Error: this script is for macOS. See helm/networking/README.md for other devices."
  exit 1
fi

# This copy holds the certificate only, never its key
mkdir -p "$(dirname "$CA_FILE")"
NEW_FILE=$(mktemp)
trap 'rm -f "$NEW_FILE"' EXIT
kubectl get configmap homecloud-ca -n vault -o jsonpath='{.data.ca\.crt}' > "$NEW_FILE"
openssl x509 -in "$NEW_FILE" -noout
cp "$NEW_FILE" "$CA_FILE"
chmod 644 "$CA_FILE"

openssl x509 -in "$CA_FILE" -noout -subject -enddate -fingerprint -sha256

if security verify-cert -c "$CA_FILE" &>/dev/null; then
  echo "This Mac already trusts it."
else
  echo "Adding it to your login keychain. macOS will ask for your password."
  security add-trusted-cert -r trustRoot -k "$KEYCHAIN" "$CA_FILE"
  security verify-cert -c "$CA_FILE" >/dev/null
  echo "This Mac now trusts it. Restart your browser if it was open."
fi

echo "For phones and other computers, open http://trust.homecloud.internal on them"

#!/bin/bash
set -euo pipefail

CERT_NAME="${1:-DeskPortal Local Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
    echo "Code signing certificate already exists: ${CERT_NAME}"
    exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

cat > "${TMP_DIR}/cert.cfg" << EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}

[ codesign_ext ]
basicConstraints = critical, CA:FALSE
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMP_DIR}/key.pem" \
    -out "${TMP_DIR}/cert.pem" \
    -days 3650 \
    -config "${TMP_DIR}/cert.cfg" 2>/dev/null

P12_PASS="$(openssl rand -hex 16)"
PASS_FILE="${TMP_DIR}/p12.pass"
printf '%s' "${P12_PASS}" > "${PASS_FILE}"
chmod 600 "${PASS_FILE}"

if openssl pkcs12 -export -legacy \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -out "${TMP_DIR}/cert.p12" \
    -passout "file:${PASS_FILE}" 2>/dev/null; then
    :
else
    openssl pkcs12 -export \
        -inkey "${TMP_DIR}/key.pem" \
        -in "${TMP_DIR}/cert.pem" \
        -out "${TMP_DIR}/cert.p12" \
        -passout "file:${PASS_FILE}" 2>/dev/null
fi

security import "${TMP_DIR}/cert.p12" \
    -k "${KEYCHAIN}" \
    -P "${P12_PASS}" \
    -T /usr/bin/codesign

echo "Imported certificate into login keychain."
echo "Trusting certificate for code signing (macOS may prompt for your login password once)..."
if security add-trusted-cert -r trustRoot -p codeSign -k "${KEYCHAIN}" "${TMP_DIR}/cert.pem"; then
    echo "Created and trusted local code signing certificate: ${CERT_NAME}"
else
    echo "Certificate imported, but trusting requires confirmation in Keychain Access:"
    echo "  Open Keychain Access -> login -> '${CERT_NAME}' -> Trust -> Code Signing -> Always Trust"
fi

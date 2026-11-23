#!/usr/bin/env bash
# Generate and install a self-signed code-signing identity for Centipede dev builds.
#
# Why: macOS Sequoia keys Local Network (TCC) grants by codesign identity. Ad-hoc
# signing (`-`) produces a fresh signature on every rebuild → grant invalidated
# → URLSession reports -1009 with no re-prompt. A stable identity preserves the
# grant across rebuilds.
#
# Idempotent:
#   (no flag)         identity in the keychain -> no-op. Cert + key files in
#                     ~/.config/centipede/codesign (p12, or key+crt) but identity
#                     missing -> re-import them; incomplete files -> refuse.
#                     No files at all -> generate. Never overwrites files.
#   --import <p12>    import an exported identity (new release machine).
# To rotate on purpose, delete the files in ~/.config/centipede/codesign and the
# "Centipede Dev" keychain items, then re-run; every TCC grant resets.
#
# We do NOT install the cert as a trusted root. Codesign signs with it either way,
# and TCC keys grants on the signing identity, not Gatekeeper trust. Self-signed
# binaries will get a Gatekeeper warning if launched from outside /Applications,
# which is fine for `make install` (installs to /Applications) and for tests.

set -euo pipefail

CERT_NAME="Centipede Dev"
CONFIG_DIR="${HOME}/.config/centipede/codesign"
KEY="${CONFIG_DIR}/centipede-dev.key"
CRT="${CONFIG_DIR}/centipede-dev.crt"
P12="${CONFIG_DIR}/centipede-dev.p12"
CNF="${CONFIG_DIR}/centipede-dev.cnf"
# Local-only passphrase. The .p12 lives in a 0700 directory in $HOME; this
# string only exists to satisfy macOS's `security` tool, which rejects empty
# passwords with newer OpenSSL output.
P12_PASS="centipede"
# CENTIPEDE_KEYCHAIN overrides the target keychain (used to test this script
# against a throwaway keychain; normal use leaves it unset).
LOGIN_KC="${CENTIPEDE_KEYCHAIN:-${HOME}/Library/Keychains/login.keychain-db}"

usage() {
  echo "usage: $0 [--import path/to/centipede-dev.p12]" >&2
  exit 2
}

IMPORT_P12=""
case "${1:-}" in
  "") ;;
  --import)
    [ $# -eq 2 ] || usage
    IMPORT_P12="$2"
    ;;
  *) usage ;;
esac

# True when the keychain holds the cert and its private key. Not `-v`: the
# self-signed cert is untrusted, so it never counts as a "valid" identity.
identity_present() {
  local out
  out="$(security find-identity -p codesigning "${LOGIN_KC}" 2>/dev/null || true)"
  grep -qF "\"${CERT_NAME}\"" <<<"${out}"
}

# import_p12 <file> <passphrase>: import into the keychain and authorize
# codesign/security to use the private key without prompts.
import_p12() {
  security import "$1" \
    -f pkcs12 \
    -k "${LOGIN_KC}" \
    -P "$2" \
    -T /usr/bin/codesign \
    -T /usr/bin/security
}

# Sign a throwaway binary and confirm the authority is set.
smoke_test() {
  local test_bin info
  test_bin="$(mktemp -t centipede-codesign-test.XXXXXX)"
  cp /bin/echo "${test_bin}"
  if codesign -f -s "${CERT_NAME}" --keychain "${LOGIN_KC}" "${test_bin}" >/dev/null 2>&1; then
    info="$(codesign -dvv "${test_bin}" 2>&1)"
    if grep -q "^Authority=${CERT_NAME}\$" <<<"${info}"; then
      rm -f "${test_bin}"
      return 0
    fi
  fi
  rm -f "${test_bin}"
  return 1
}

if [ -n "${IMPORT_P12}" ]; then
  [ -f "${IMPORT_P12}" ] || { echo "✗ ${IMPORT_P12}: no such file" >&2; exit 1; }
  if identity_present; then
    echo "[skip] '${CERT_NAME}' already in keychain."
    exit 0
  fi
  pass="${CENTIPEDE_P12_PASSWORD:-}"
  if [ -z "${pass}" ] && [ -t 0 ]; then
    read -r -s -p "Passphrase for ${IMPORT_P12} (empty = '${P12_PASS}'): " pass
    echo
  fi
  import_p12 "${IMPORT_P12}" "${pass:-${P12_PASS}}"
  identity_present || { echo "✗ imported, but there is no '${CERT_NAME}' signing identity in the keychain. Was the p12 exported with its private key?" >&2; exit 1; }
  smoke_test || { echo "✗ codesign smoke-test failed after import." >&2; exit 1; }
  echo "✓ Imported '${CERT_NAME}'. Smoke-test sign + verify passed."
  exit 0
fi

if identity_present; then
  echo "[skip] '${CERT_NAME}' already in keychain."
  security find-identity -p codesigning "${LOGIN_KC}" | grep -F "${CERT_NAME}" || true
  exit 0
fi

if [ -e "${P12}" ] || [ -e "${KEY}" ] || [ -e "${CRT}" ]; then
  # Some identity files exist but the keychain lost the identity (new
  # keychain, rebuilt login keychain, ...). Re-import them; NEVER generate a
  # new identity over them: a new cert means a new leaf hash, which silently
  # breaks every existing TCC (Local Network) grant and designated requirement.
  if [ -f "${P12}" ]; then
    echo "Identity missing from keychain; re-importing ${P12}."
    import_p12 "${P12}" "${P12_PASS}"
  elif [ -f "${KEY}" ] && [ -f "${CRT}" ]; then
    echo "Identity missing from keychain; re-importing ${CRT} and ${KEY}."
    tmp_p12="$(mktemp -t centipede-dev-reimport.XXXXXX)"
    trap 'rm -f "${tmp_p12}"' EXIT
    openssl pkcs12 -export -legacy \
      -out "${tmp_p12}" \
      -inkey "${KEY}" -in "${CRT}" \
      -name "${CERT_NAME}" \
      -passout "pass:${P12_PASS}" >/dev/null 2>&1
    import_p12 "${tmp_p12}" "${P12_PASS}"
  else
    echo "✗ Incomplete identity files in ${CONFIG_DIR} (need ${P12##*/}, or both ${KEY##*/} and ${CRT##*/})." >&2
    echo "  Refusing to generate a new identity over them. Restore the missing files, use" >&2
    echo "  --import <p12> from your backup, or delete them yourself to rotate (resets every TCC grant)." >&2
    exit 1
  fi
  identity_present || { echo "✗ imported, but there is no '${CERT_NAME}' signing identity in the keychain." >&2; exit 1; }
  smoke_test || { echo "✗ codesign smoke-test failed after re-import." >&2; exit 1; }
  echo "✓ Re-imported '${CERT_NAME}' (same cert, leaf hash unchanged). Smoke-test passed."
  exit 0
fi

mkdir -p "${CONFIG_DIR}"
chmod 700 "${CONFIG_DIR}"

cat > "${CNF}" << 'EOF'
[ req ]
distinguished_name = req_distinguished_name
req_extensions     = v3_req
prompt             = no

[ req_distinguished_name ]
CN = Centipede Dev

[ v3_req ]
basicConstraints   = CA:FALSE
keyUsage           = digitalSignature
extendedKeyUsage   = codeSigning
EOF

openssl req -x509 -newkey rsa:2048 \
  -keyout "${KEY}" -out "${CRT}" \
  -days 3650 -nodes \
  -config "${CNF}" -extensions v3_req >/dev/null 2>&1

# -legacy: OpenSSL 3 defaults to PBKDF2/SHA256/AES256 which macOS's security
# tool can't decrypt. The legacy mode (RC2/SHA1) round-trips fine.
openssl pkcs12 -export -legacy \
  -out "${P12}" \
  -inkey "${KEY}" -in "${CRT}" \
  -name "${CERT_NAME}" \
  -passout "pass:${P12_PASS}" >/dev/null 2>&1

import_p12 "${P12}" "${P12_PASS}"

if smoke_test; then
  echo "✓ Installed '${CERT_NAME}'. Smoke-test sign + verify passed."
  echo "  cert:  ${CRT}"
  echo "  p12:   ${P12} (passphrase: ${P12_PASS})"
  echo
  echo "  project.yml already references this identity. Next:"
  echo "    make clean && make install-app"
  echo "    tccutil reset All io.github.majorgreys.Centipede"
  echo "    open /Applications/Centipede.app"
  echo "  Approve the Local Network prompt once. Subsequent rebuilds keep the grant."
else
  echo "✗ codesign smoke-test failed. Investigate before running make install." >&2
  exit 1
fi

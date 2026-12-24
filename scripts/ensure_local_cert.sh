#!/usr/bin/env bash
set -euo pipefail

# Persistent 10-year Local Code-Signing Certificate Anchor for ScrollAxis.
# - Always resolves to an UNAMBIGUOUS 40-character SHA-1 certificate fingerprint (never an ambiguous Common Name),
#   pinned in `~/.config/scrollaxis-signing/scrollaxis-signer.sha1` (strictly outside Git).
# - Keeps `designated => identifier "org.scrollaxis.app" and certificate leaf = H"..."` stable across all local
#   rebuilds and in-app GitHub Releases OTA updates so macOS 27.3+ `System & App Protection Override` grants persist!

CERT_NAME="ScrollAxis Local Signer"
VAULT_DIR="${HOME}/.config/scrollaxis-signing"
P12_FILE="${VAULT_DIR}/scrollaxis-signer.p12"
CER_FILE="${VAULT_DIR}/scrollaxis-signer.cer"
PASS_FILE="${VAULT_DIR}/scrollaxis-signer.pass"
SHA1_PIN_FILE="${VAULT_DIR}/scrollaxis-signer.sha1"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
if [[ ! -f "${KEYCHAIN}" ]]; then
    KEYCHAIN="${HOME}/Library/Keychains/login.keychain"
fi

list_valid_identities() {
    security find-identity -v -p codesigning "${KEYCHAIN}" 2>/dev/null || true
}

ensure_cert_in_keychain() {
    if list_valid_identities | grep -q "\"${CERT_NAME}\""; then
        return 0
    fi

    mkdir -p "${VAULT_DIR}"
    chmod 700 "${VAULT_DIR}"

    if [[ ! -f "${P12_FILE}" || ! -f "${PASS_FILE}" || ! -f "${CER_FILE}" ]]; then
        TMP_DIR="$(mktemp -d)"
        trap 'rm -rf "${TMP_DIR}"' EXIT

        LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 28 > "${PASS_FILE}" || true
        if [[ ! -s "${PASS_FILE}" ]]; then
            openssl rand -hex 16 > "${PASS_FILE}"
        fi
        chmod 600 "${PASS_FILE}"
        P12_PASS="$(cat "${PASS_FILE}")"

        cat > "${TMP_DIR}/openssl.cnf" <<EOF
[ req ]
distinguished_name = req_dn
x509_extensions = codesign_ext
prompt = no

[ req_dn ]
CN = ${CERT_NAME}
O = ScrollAxis Open Source

[ codesign_ext ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

        /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "${TMP_DIR}/key.pem" \
            -out "${CER_FILE}" \
            -days 3650 \
            -config "${TMP_DIR}/openssl.cnf" >/dev/null 2>&1

        /usr/bin/openssl pkcs12 -export \
            -inkey "${TMP_DIR}/key.pem" \
            -in "${CER_FILE}" \
            -name "${CERT_NAME}" \
            -out "${P12_FILE}" \
            -passout "pass:${P12_PASS}" >/dev/null 2>&1

        chmod 600 "${P12_FILE}" "${CER_FILE}"
    fi

    P12_PASS="$(cat "${PASS_FILE}")"
    security import "${P12_FILE}" -k "${KEYCHAIN}" -P "${P12_PASS}" -T /usr/bin/codesign -A >/dev/null 2>&1 || true
    if ! list_valid_identities | grep -q "\"${CERT_NAME}\""; then
        security add-trusted-cert -d -r trustRoot -p codeSign -k "${KEYCHAIN}" "${CER_FILE}" >/dev/null 2>&1 || true
    fi
}

extract_first_sha1_matching() {
    local pattern="$1"
    list_valid_identities | grep "${pattern}" | head -n 1 | awk '{print $2}' || true
}

resolve_signing_identity() {
    if [[ -n "${SIGN_IDENTITY:-}" ]]; then
        echo "${SIGN_IDENTITY}"
        return 0
    fi

    mkdir -p "${VAULT_DIR}" 2>/dev/null || true
    chmod 700 "${VAULT_DIR}" 2>/dev/null || true

    # 0. Reuse pinned 40-char SHA-1 fingerprint if valid in keychain
    if [[ -f "${SHA1_PIN_FILE}" ]]; then
        local pinned
        pinned="$(tr -d '[:space:]' < "${SHA1_PIN_FILE}" || true)"
        if [[ "${pinned}" =~ ^[0-9A-Fa-f]{40}$ ]] && list_valid_identities | grep -qi "${pinned}"; then
            echo "${pinned}"
            return 0
        fi
    fi

    # 1. Check ~/.config/scrollaxis-signing/scrollaxis-signer.cer SHA-1
    if [[ -f "${CER_FILE}" ]]; then
        local cer_sha1
        cer_sha1="$(/usr/bin/openssl x509 -noout -fingerprint -sha1 -in "${CER_FILE}" 2>/dev/null | sed 's/.*=//; s/://g' | tr 'a-f' 'A-F' || true)"
        if [[ "${cer_sha1}" =~ ^[0-9A-F]{40}$ ]] && list_valid_identities | grep -qi "${cer_sha1}"; then
            echo "${cer_sha1}" > "${SHA1_PIN_FILE}" 2>/dev/null || true
            echo "${cer_sha1}"
            return 0
        fi
    fi

    local sha1=""

    # 2. Prefer Developer ID Application SHA-1 if present
    sha1="$(extract_first_sha1_matching "Developer ID Application:")"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}"
        return 0
    fi

    # 3. Prefer Apple Development SHA-1 if present
    sha1="$(extract_first_sha1_matching "Apple Development:")"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}"
        return 0
    fi

    # 4. Prefer ScrollAxis Local Signer SHA-1
    sha1="$(extract_first_sha1_matching "\"${CERT_NAME}\"")"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}" > "${SHA1_PIN_FILE}" 2>/dev/null || true
        echo "${sha1}"
        return 0
    fi

    # 5. Any existing trusted *Local Signer SHA-1
    sha1="$(extract_first_sha1_matching "Local Signer\"")"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}" > "${SHA1_PIN_FILE}" 2>/dev/null || true
        echo "${sha1}"
        return 0
    fi

    # 6. Generate & trust ScrollAxis Local Signer
    ensure_cert_in_keychain || true
    sha1="$(extract_first_sha1_matching "\"${CERT_NAME}\"")"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}" > "${SHA1_PIN_FILE}" 2>/dev/null || true
        echo "${sha1}"
        return 0
    fi

    # 7. Any valid code-signing SHA-1 in login keychain
    sha1="$(list_valid_identities | grep '"' | head -n 1 | awk '{print $2}' || true)"
    if [[ "${sha1}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "${sha1}"
        return 0
    fi

    echo "-"
}

is_developer_id_identity() {
    local id="$1"
    if [[ "${id}" == Developer\ ID\ Application:* ]]; then
        return 0
    fi
    if [[ "${id}" =~ ^[0-9A-Fa-f]{40}$ ]] && list_valid_identities | grep -i "${id}" | grep -q "Developer ID Application:"; then
        return 0
    fi
    return 1
}

format_identity_label() {
    local id="$1"
    if [[ "${id}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        local cn
        cn="$(list_valid_identities | grep -i "${id}" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
        if [[ -n "${cn}" ]]; then
            echo "${cn} [${id}]"
            return 0
        fi
    fi
    echo "${id}"
}

sign_bundle() {
    local target_bundle="$1"
    local identity
    identity="$(resolve_signing_identity)"
    echo "    Signing $(basename "${target_bundle}") with identity: $(format_identity_label "${identity}")"

    # If signing ScrollAxis.app during OTA update, also re-sign the archived ScrollAxisPrefPane.zip payload inside Resources!
    local pane_zip="${target_bundle}/Contents/Resources/ScrollAxisPrefPane.zip"
    if [[ -f "${pane_zip}" ]]; then
        local tmp_pane_dir
        tmp_pane_dir="$(mktemp -d)"
        if /usr/bin/ditto -x -k "${pane_zip}" "${tmp_pane_dir}" 2>/dev/null && [[ -d "${tmp_pane_dir}/ScrollAxis.prefPane" ]]; then
            if is_developer_id_identity "${identity}"; then
                /usr/bin/codesign --force --options runtime --timestamp --sign "${identity}" "${tmp_pane_dir}/ScrollAxis.prefPane"
            else
                /usr/bin/codesign --force --sign "${identity}" "${tmp_pane_dir}/ScrollAxis.prefPane"
            fi
            rm -f "${pane_zip}"
            /usr/bin/ditto -c -k --sequesterRsrc --keepParent "${tmp_pane_dir}/ScrollAxis.prefPane" "${pane_zip}"
        fi
        rm -rf "${tmp_pane_dir}"
    fi

    if is_developer_id_identity "${identity}"; then
        /usr/bin/codesign --force --options runtime --timestamp --sign "${identity}" "${target_bundle}"
    else
        /usr/bin/codesign --force --sign "${identity}" "${target_bundle}"
    fi
}

sign_disk_image() {
    local dmg_path="$1"
    local identity
    identity="$(resolve_signing_identity)"
    if [[ "${identity}" != "-" ]]; then
        echo "    Signing disk image $(basename "${dmg_path}") with identity: $(format_identity_label "${identity}")"
        /usr/bin/codesign --force --sign "${identity}" "${dmg_path}"
    fi
}

if [[ "${1:-}" == "--print-identity" ]]; then
    resolve_signing_identity
elif [[ "${1:-}" == "--resign-bundle" && -n "${2:-}" ]]; then
    sign_bundle "$2"
elif [[ "${1:-}" == "--sign-file" && -n "${2:-}" ]]; then
    sign_disk_image "$2"
else
    ensure_cert_in_keychain
    resolve_signing_identity
fi

#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────────────────────────────────────
# Sync every catalog asset in this repository to the Camunda Hub Catalog.
#
# Discovers each asset directory (a README.md plus the .json element template it
# references in its frontmatter), builds a single multipart/form-data request,
# and submits the full desired state to the Hub Catalog ingestion endpoint.
#
# Because the submission is the complete desired state, any asset that exists in
# the Catalog for this source but is absent from this submission is unpublished.
# Assets of other sources stay untouched.
#
# Required environment variables:
#   CAMUNDA_CONSOLE_CLIENT_ID         OAuth client ID
#   CAMUNDA_CONSOLE_CLIENT_SECRET     OAuth client secret
#
# Optional environment variables (default to the SaaS values below; override for
# Self-Managed):
#   CAMUNDA_OAUTH_URL             Token issuer URL
#   CAMUNDA_HUB_BASE_URL          Camunda Hub API base URL (without /api/v2)
#   CAMUNDA_CONSOLE_OAUTH_AUDIENCE    Token audience passed in the token request.
#                                     In Self-Managed, set this to an empty value:
#                                     Management Identity adds the
#                                     web-modeler-public-api audience to the token
#                                     itself.
#   CAMUNDA_CATALOG_SOURCE            Identifier that scopes the assets to this
#                                     repository. Defaults to the "owner/repo"
#                                     name of the origin remote. Set to an empty
#                                     value to ingest without a source.
#
# See README.md for the values to use in SaaS and Self-Managed.
# ──────────────────────────────────────────────────────────────────────────────

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# --- Defaults -----------------------------------------------------------------
#
# These default to the SaaS values so the script works out of the box with only
# the client credentials set. For Self-Managed, override them with your
# installation's values (see README.md).

: "${CAMUNDA_OAUTH_URL:=https://login.cloud.camunda.io/oauth/token}"
: "${CAMUNDA_HUB_BASE_URL:=https://hub.camunda.io}"
: "${CAMUNDA_CONSOLE_OAUTH_AUDIENCE=api.cloud.camunda.io}"

# Scope the assets to this repository. The source defaults to the "owner/repo"
# name of the origin remote (for example, "camunda/catalog-template"), so local
# runs and the GitHub Actions workflow use the same source. When no origin
# remote is available, the assets are ingested without a source.
if [[ -z "${CAMUNDA_CATALOG_SOURCE+x}" ]]; then
  ORIGIN_URL="$(git -C "${REPO_ROOT}" remote get-url origin 2>/dev/null || true)"
  if [[ -n "${ORIGIN_URL}" ]]; then
    ORIGIN_URL="${ORIGIN_URL%/}"
    CAMUNDA_CATALOG_SOURCE="$(printf '%s' "${ORIGIN_URL%.git}" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')"
  fi
fi

# --- Validate required environment variables ----------------------------------

MISSING_VARS=()
if [[ -z "${CAMUNDA_CONSOLE_CLIENT_ID:-}" ]]; then
  MISSING_VARS+=(CAMUNDA_CONSOLE_CLIENT_ID)
fi
if [[ -z "${CAMUNDA_CONSOLE_CLIENT_SECRET:-}" ]]; then
  MISSING_VARS+=(CAMUNDA_CONSOLE_CLIENT_SECRET)
fi

if [[ "${#MISSING_VARS[@]}" -gt 0 ]]; then
  echo "Error: the following required environment variables are not set:" >&2
  for var in "${MISSING_VARS[@]}"; do
    echo "  ${var}" >&2
  done
  echo "Export them in your shell when running locally, or store them as repository secrets and reference them in the workflow. See README.md for details." >&2
  exit 1
fi

# --- Authenticate -------------------------------------------------------------

echo "Requesting access token..."

# The audience request parameter is only used in SaaS. In Self-Managed the
# audience is added to the token by Management Identity, so set the variable to an empty value.
AUDIENCE_ARG=()
if [[ -n "${CAMUNDA_CONSOLE_OAUTH_AUDIENCE:-}" ]]; then
  AUDIENCE_ARG=(--data-urlencode "audience=${CAMUNDA_CONSOLE_OAUTH_AUDIENCE}")
fi

ACCESS_TOKEN=$(curl --silent --fail --request POST "${CAMUNDA_OAUTH_URL}" \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=client_credentials' \
  "${AUDIENCE_ARG[@]}" \
  --data-urlencode "client_id=${CAMUNDA_CONSOLE_CLIENT_ID}" \
  --data-urlencode "client_secret=${CAMUNDA_CONSOLE_CLIENT_SECRET}" | jq -r '.access_token')

if [[ -z "${ACCESS_TOKEN}" || "${ACCESS_TOKEN}" == "null" ]]; then
  echo "Error: failed to obtain an access token." >&2
  exit 1
fi

echo "Authentication successful."

# --- Collect each asset's template and README parts ---------------------------
#
# The multipart filename carries the asset directory as a prefix (for example,
# notify-customer/README.md) so Hub can resolve the README's `template:`
# reference relative to that directory and pair the two parts.

FORM_ARGS=()
ASSET_COUNT=0

while IFS= read -r -d '' readme; do
  asset_dir="$(dirname "${readme}")"
  rel_dir="${asset_dir#"${REPO_ROOT}/"}"

  # Read the template filename from the README frontmatter `template:` field.
  template_filename=$(awk '
    /^---[[:space:]]*$/ { delim++; next }
    delim == 1 && /^template:/ { sub(/^template:[[:space:]]*/, ""); print; exit }
  ' "${readme}")

  if [[ -z "${template_filename}" ]]; then
    echo "Warning: ${rel_dir}/README.md has no 'template:' frontmatter — skipping." >&2
    continue
  fi

  template_path="${asset_dir}/${template_filename}"
  if [[ ! -f "${template_path}" ]]; then
    echo "Warning: ${rel_dir}/${template_filename} not found — skipping." >&2
    continue
  fi

  FORM_ARGS+=(-F "template=@${template_path};type=application/json;filename=${rel_dir}/${template_filename}")
  FORM_ARGS+=(-F "readme=@${readme};type=text/markdown;filename=${rel_dir}/README.md")
  ASSET_COUNT=$((ASSET_COUNT + 1))
done < <(find "${REPO_ROOT}" -name README.md \
  -not -path '*/.git/*' \
  -not -path '*/.github/*' \
  -not -path "${REPO_ROOT}/README.md" \
  -print0 | sort -z)

if [[ "${ASSET_COUNT}" -eq 0 ]]; then
  echo "No assets found. Each asset needs a directory with a README.md and the" >&2
  echo "JSON element template it references in its 'template:' frontmatter." >&2
  exit 1
fi

SOURCE_ARGS=()
if [[ -n "${CAMUNDA_CATALOG_SOURCE:-}" ]]; then
  SOURCE_ARGS=(-F "source=${CAMUNDA_CATALOG_SOURCE}")
  echo "Submitting ${ASSET_COUNT} asset(s) to the Catalog (source: ${CAMUNDA_CATALOG_SOURCE})..."
else
  echo "Submitting ${ASSET_COUNT} asset(s) to the Catalog (no source)..."
fi

# --- Submit the full desired state --------------------------------------------

RESPONSE=$(curl --silent --show-error --fail-with-body --request PUT \
  "${CAMUNDA_HUB_BASE_URL}/api/v2/catalog/assets/ingestion" \
  --header "Authorization: Bearer ${ACCESS_TOKEN}" \
  "${SOURCE_ARGS[@]}" \
  "${FORM_ARGS[@]}") || {
  printf 'Error: Catalog sync failed.\n%s\n' "${RESPONSE}" >&2
  exit 1
}

if [[ -n "${RESPONSE}" ]]; then
  printf '%s\n' "${RESPONSE}"
fi
echo "Catalog sync completed successfully."

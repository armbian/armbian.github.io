#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------
SOURCE_OF_TRUTH="${SOURCE_OF_TRUTH:-rsync://fi.mirror.armbian.de}"
OS_DIR="${OS_DIR:-./os}"
BOARD_DIR="${BOARD_DIR:-./build/config/boards}"
REUSABLE_FILE="${REUSABLE_FILE:-./release-targets/reusable.yml}"
THIRD_PARTY_FILE="${THIRD_PARTY_FILE:-./release-targets/third-party.yml}"

# Board documentation assets, published from this repository to the cache
# mirrors. A field stays empty when the board has no such file.
BOARD_ASSETS_DIR="${BOARD_ASSETS_DIR:-.}"
BOARD_ASSETS_URL="${BOARD_ASSETS_URL:-https://cache.armbian.com}"

# asset_url <dir> <slug> <extension>
asset_url() {
  [[ -f "${BOARD_ASSETS_DIR}/${1}/${2}.${3}" ]] && printf '%s/%s/%s.%s' "${BOARD_ASSETS_URL}" "${1}" "${2}" "${3}"
  return 0
}
OUT="${OUT:-armbian-images.json}"

# -----------------------------------------------------------------------------
# Zoho Bigin configuration (optional enrichment)
# -----------------------------------------------------------------------------
BIGIN_ENABLE="${BIGIN_ENABLE:-true}"
BIGIN_API_BASE="${BIGIN_API_BASE:-https://www.zohoapis.eu/bigin/v2}"
ZOHO_OAUTH_TOKEN_URL="${ZOHO_OAUTH_TOKEN_URL:-https://accounts.zoho.eu/oauth/v2/token}"

# Accounts: custom field that contains company slug (must match board_vendor)
BIGIN_COMPANY_SLUG_FIELD="${BIGIN_COMPANY_SLUG_FIELD:-Company_slug}"
BIGIN_ACCOUNT_FIELDS="Account_Name,Website,${BIGIN_COMPANY_SLUG_FIELD}"

# Pipelines (confirmed keys): Boards, Closing_Date, Stage
BIGIN_PLATINUM_MODULE="${BIGIN_PLATINUM_MODULE:-Pipelines}"
BIGIN_PLATINUM_BOARDS_FIELD="${BIGIN_PLATINUM_BOARDS_FIELD:-Boards}"
BIGIN_PLATINUM_UNTIL_FIELD="${BIGIN_PLATINUM_UNTIL_FIELD:-Closing_Date}"
BIGIN_PLATINUM_STATUS_FIELD="${BIGIN_PLATINUM_STATUS_FIELD:-Stage}"
BIGIN_PLATINUM_FIELDS="${BIGIN_PLATINUM_STATUS_FIELD},${BIGIN_PLATINUM_UNTIL_FIELD},${BIGIN_PLATINUM_BOARDS_FIELD}"

# -----------------------------------------------------------------------------
# Requirements
# -----------------------------------------------------------------------------
need() { command -v "$1" >/dev/null || { echo "ERROR: missing '$1'" >&2; exit 1; }; }
need rsync gh jq jc python3 find grep sed cut awk sort mktemp curl date

[[ -f "${OS_DIR}/exposed.map" ]] || { echo "ERROR: ${OS_DIR}/exposed.map not found" >&2; exit 1; }
[[ -d "${BOARD_DIR}" ]] || { echo "ERROR: board directory not found: ${BOARD_DIR}" >&2; exit 1; }

TODAY_UTC="$(date -u +%F)"

# -----------------------------------------------------------------------------
# Extract variable from board config
# -----------------------------------------------------------------------------
extract_cfg_var() {
  local file="$1" var="$2"
  awk -v var="$var" '
    {
      line=$0
      sub(/[ \t]*#.*/, "", line)
      if (line ~ var"[ \t]*=") {
        sub(/^.*=/,"",line)
        gsub(/^["'\'']|["'\'']$/,"",line)
        print line; exit
      }
    }' "$file" 2>/dev/null || true
}

# -----------------------------------------------------------------------------
# Load board metadata + track incomplete metadata (file-based, set -u safe)
# -----------------------------------------------------------------------------
declare -A BOARD_NAME_MAP=()
declare -A BOARD_VENDOR_MAP=()
declare -A BOARD_SUPPORT_MAP=()
declare -A BOARD_INTRODUCED_MAP=()

MISSING_META_FILE="$(mktemp)"
trap 'rm -f "$MISSING_META_FILE"' EXIT

while IFS= read -r cfg; do
  slug="$(basename "${cfg%.*}")"
  slug="${slug,,}"

  name="$(extract_cfg_var "$cfg" BOARD_NAME)"
  vendor="$(extract_cfg_var "$cfg" BOARD_VENDOR)"
  introduced="$(extract_cfg_var "$cfg" INTRODUCED)"
  support="${cfg##*.}"; support="${support,,}"


  [[ -n "$name" ]]   && BOARD_NAME_MAP["$slug"]="$name"
  [[ -n "$vendor" ]] && BOARD_VENDOR_MAP["$slug"]="$vendor"
  [[ -n "$support" ]] && BOARD_SUPPORT_MAP["$slug"]="$support"
  [[ -n "$introduced" ]] && BOARD_INTRODUCED_MAP["$slug"]="$introduced"

  if [[ -z "$name" || -z "$vendor" ]]; then
    printf '%s\n' "$slug" >>"$MISSING_META_FILE"
  fi
done < <(
  find "$BOARD_DIR" -maxdepth 1 -type f \
    \( -name "*.conf" -o -name "*.csc" -o -name "*.wip" -o -name "*.tvb" -o -name "*.eos" \) \
  | sort
)

# -----------------------------------------------------------------------------
# Load virtual boards from reusable.yml
# Boards that reuse artifact sets from other boards but with custom metadata
# -----------------------------------------------------------------------------
declare -A REUSABLE_BOARD_USES=()       # board_slug -> target_board_slug
declare -A REUSABLE_BOARD_BRANCH=()     # board_slug -> branch_filter (optional)
declare -A REUSABLE_BOARD_EXT=()        # board_slug -> file_extension_filter (optional)
declare -A REUSABLE_BOARD_META=()       # board_slug -> "name|vendor|support"
declare -A HIDDEN_BOARDS=()             # board_slug -> 1 (no own download entries)
declare -A REUSABLE_BOARD_APP=()        # board_slug -> image suffix filter (optional)
declare -A MARKER_APPS=()               # image suffix -> 1 (parsed into APP)
declare -A EXCLUSIVE_APPS=()            # "base_slug|suffix" -> 1 (not on the base board page)

if [[ -f "$REUSABLE_FILE" ]]; then
  echo "▶ Loading reusable board definitions from ${REUSABLE_FILE}…" >&2

  # \x1f, not tab: whitespace IFS merges empty fields and shifts the rest.
  while IFS=$'\x1f' read -r slug name vendor support uses branch ext introduced app exclusive; do
    slug="${slug,,}"
    [[ -z "$slug" ]] && continue

    # Store the reusable board mapping
    REUSABLE_BOARD_USES["$slug"]="${uses:-}"
    REUSABLE_BOARD_BRANCH["$slug"]="${branch:-}"
    REUSABLE_BOARD_EXT["$slug"]="${ext:-}"
    REUSABLE_BOARD_META["$slug"]="${name:-}|${vendor:-}|${support:-}"
    REUSABLE_BOARD_APP["$slug"]="${app:-}"
    if [[ -n "$app" ]]; then
      MARKER_APPS["$app"]=1
      [[ "${exclusive,,}" == "true" ]] && EXCLUSIVE_APPS["${uses}|${app}"]=1
    fi

    # Add to board maps (overwrites if exists)
    [[ -n "$name" ]] && BOARD_NAME_MAP["$slug"]="$name"
    [[ -n "$vendor" ]] && BOARD_VENDOR_MAP["$slug"]="$vendor"
    [[ -n "$support" ]] && BOARD_SUPPORT_MAP["$slug"]="$support"
    [[ -n "$introduced" ]] && BOARD_INTRODUCED_MAP["$slug"]="$introduced"

    ext_msg="${ext:+ (ext: ${ext})}"
    echo "  - ${slug} → ${uses}${branch:+ (branch: ${branch})}${ext_msg}${app:+ (app: ${app})}" >&2
  done < <(
    python3 -c "
import yaml, sys
try:
    with open('$REUSABLE_FILE') as f:
        data = yaml.safe_load(f)
    for b in data.get('boards', []):
        print('\x1f'.join([
            str(b.get('board_slug', '')),
            str(b.get('board_name', '')),
            str(b.get('board_vendor', '')),
            str(b.get('board_support', '')),
            str(b.get('uses', '')),
            str(b.get('branch', '')),
            str(b.get('file_extension', '')),
            str(b.get('board_introduced', '')),
            str(b.get('app', '') or ''),
            str(b.get('exclusive', False))
        ]))
except Exception as e:
    sys.stderr.write(f'Error loading reusable.yml: {e}\n')
    sys.exit(0)
" 2>/dev/null || true
  )

  echo "  - Reusable boards loaded: ${#REUSABLE_BOARD_USES[@]}" >&2

  # Boards listed under "hide:" get no download entries of their own. Their
  # images still reach every reusable board that uses them.
  while IFS= read -r slug; do
    [[ -n "$slug" ]] && HIDDEN_BOARDS["${slug,,}"]=1
  done < <(
    python3 -c "
import yaml
with open('$REUSABLE_FILE') as f:
    data = yaml.safe_load(f) or {}
for s in data.get('hide') or []:
    print(s)
" 2>/dev/null || true
  )
  echo "  - Hidden boards: ${!HIDDEN_BOARDS[*]}" >&2
else
  echo "ℹ️  Reusable board file not found: ${REUSABLE_FILE}" >&2
fi

# -----------------------------------------------------------------------------
# Optional: Load company data from Bigin keyed by company_slug (matches board_vendor)
# -----------------------------------------------------------------------------
declare -A COMPANY_NAME_BY_SLUG=()
declare -A COMPANY_WEBSITE_BY_SLUG=()

# Platinum support: store latest until-date per board_slug
declare -A PLATINUM_UNTIL_BY_BOARD=()

get_zoho_access_token() {
  local client_id="${ZOHO_CLIENT_ID:-}"
  local client_secret="${ZOHO_CLIENT_SECRET:-}"
  local refresh_token="${ZOHO_REFRESH_TOKEN:-}"

  if [[ -z "$client_id" || -z "$client_secret" || -z "$refresh_token" ]]; then
    echo ""
    return 0
  fi

  curl -sH "Content-type: multipart/form-data" \
    -F refresh_token="$refresh_token" \
    -F client_id="$client_id" \
    -F client_secret="$client_secret" \
    -F grant_type=refresh_token \
    -X POST "$ZOHO_OAUTH_TOKEN_URL" \
  | jq -r '.access_token // empty'
}

# Keep the latest ISO date/timestamp string lexicographically
max_date() {
  local a="$1" b="$2"
  [[ -z "$a" ]] && { echo "$b"; return; }
  [[ -z "$b" ]] && { echo "$a"; return; }
  [[ "$a" < "$b" ]] && echo "$b" || echo "$a"
}

# Convert "2025-06-25" or "2025-06-25T..." -> "2025-06-25"
date_only() {
  local s="$1"
  s="${s%%T*}"
  echo "$s"
}

load_bigin_companies() {
  local token="$1"
  [[ -n "$token" ]] || return 0

  echo "▶ Fetching Bigin company data…" >&2
  echo "  - fields: ${BIGIN_ACCOUNT_FIELDS}" >&2
  echo "  - company slug field: ${BIGIN_COMPANY_SLUG_FIELD}" >&2
  echo "  - join key: board_vendor == company_slug" >&2

  local page=1 per_page=200 more="true"
  local loaded=0

  while [[ "$more" == "true" ]]; do
    local resp="/tmp/bigin-accounts-${page}.json"

    curl -s \
      -H "Authorization: Zoho-oauthtoken ${token}" \
      "${BIGIN_API_BASE}/Accounts?fields=${BIGIN_ACCOUNT_FIELDS}&per_page=${per_page}&page=${page}" \
      > "$resp"

    if ! jq -e '.data' "$resp" >/dev/null 2>&1; then
      echo "WARNING: Bigin Accounts response missing .data (page=${page}); skipping company enrichment." >&2
      jq '.' "$resp" >&2 || true
      return 0
    fi

    while IFS=$'\t' read -r slug name website desc; do
      slug="${slug,,}"
      [[ -z "$slug" ]] && continue
      COMPANY_NAME_BY_SLUG["$slug"]="$name"
      COMPANY_WEBSITE_BY_SLUG["$slug"]="$website"
      ((loaded++)) || true
    done < <(
      jq -r --arg f "$BIGIN_COMPANY_SLUG_FIELD" '
        (.data // [])
        | map({
            slug: (.[ $f ] // "" | tostring),
            name: (.Account_Name // "" | tostring),
            website: (.Website // "" | tostring),
          })
        | .[]
        | select(.slug != "")
        | [.slug,.name,.website,.desc] | @tsv
      ' "$resp"
    )

    more="$(jq -r '.info.more_records // false' "$resp")"
    page=$((page + 1))
    [[ "$page" -le 50 ]] || { echo "WARNING: Bigin Accounts pagination safety cap hit; stopping." >&2; break; }
  done

  echo "  - Bigin company slugs loaded: ${#COMPANY_NAME_BY_SLUG[@]} (rows processed: ${loaded})" >&2
}

load_bigin_platinum_support() {
  local token="$1"
  [[ -n "$token" ]] || return 0

  echo "▶ Fetching Bigin platinum support from ${BIGIN_PLATINUM_MODULE}…" >&2
  echo "  - fields: ${BIGIN_PLATINUM_FIELDS}" >&2
  echo "  - rule: map Boards tokens -> board_slug; ignore Stage=Cancelled/Canceled; latest Closing_Date wins" >&2

  local per_page=200
  local page_token=""
  local pages=0
  local rows=0
  local nonnull=0

  while :; do
    pages=$((pages + 1))
    [[ "$pages" -le 200 ]] || { echo "WARNING: pagination safety cap hit; stopping." >&2; break; }

    local resp="/tmp/bigin-platinum-${pages}.json"
    local url="${BIGIN_API_BASE}/${BIGIN_PLATINUM_MODULE}?fields=${BIGIN_PLATINUM_FIELDS}&per_page=${per_page}"
    [[ -n "$page_token" ]] && url="${url}&page_token=${page_token}"

    curl -s -H "Authorization: Zoho-oauthtoken ${token}" "$url" > "$resp"

    if ! jq -e '.data' "$resp" >/dev/null 2>&1; then
      echo "WARNING: Bigin ${BIGIN_PLATINUM_MODULE} response missing .data; skipping platinum extraction." >&2
      jq '.' "$resp" >&2 || true
      return 0
    fi

    # Count non-null Boards on this page (just for your debug summary)
    local page_nonnull
    page_nonnull="$(jq -r --arg bf "$BIGIN_PLATINUM_BOARDS_FIELD" '
      [(.data // [])[] | .[$bf] // empty | tostring | select(. != "" and . != "null")] | length
    ' "$resp" 2>/dev/null || echo 0)"
    nonnull=$((nonnull + page_nonnull))

    # IMPORTANT: no pipe into while; use process substitution to keep map updates
    while IFS=$'\t' read -r b until; do
      b="${b,,}"
      b="$(sed -E 's/^[[:space:]]+|[[:space:]]+$//g' <<<"$b")"
      [[ -z "$b" ]] && continue

      until="$(date_only "$until")"
      [[ -z "$until" || "$until" == "null" ]] && continue

      local cur="${PLATINUM_UNTIL_BY_BOARD[$b]:-}"
      PLATINUM_UNTIL_BY_BOARD["$b"]="$(max_date "$cur" "$until")"
      rows=$((rows + 1))
    done < <(
      jq -r \
        --arg bf "$BIGIN_PLATINUM_BOARDS_FIELD" \
        --arg uf "$BIGIN_PLATINUM_UNTIL_FIELD" \
        --arg sf "$BIGIN_PLATINUM_STATUS_FIELD" '
        (.data // [])
        | map(select(((.[ $sf ] // "") | tostring | ascii_downcase) | IN("cancelled","canceled") | not))
        | .[]
        | (.[ $uf ] // "" | tostring) as $until
        | (.[ $bf ] // "" | tostring) as $boards
        | select($boards != "" and $boards != "null")
        | ($boards
            | gsub("[\r\n\t]"; " ")
            | gsub("[;]+"; ",")
            | split(",")
            | map(gsub("^\\s+|\\s+$"; ""))
            | map(select(length>0))
          )[]
        | [., $until] | @tsv
      ' "$resp"
    )

    page_token="$(jq -r '.info.next_page_token // empty' "$resp")"
    [[ -n "$page_token" ]] || break
  done

  echo "  - pages read: ${pages}" >&2
  echo "  - records with non-empty Boards seen: ${nonnull}" >&2
  echo "  - platinum boards mapped: ${#PLATINUM_UNTIL_BY_BOARD[@]} (rows processed: ${rows})" >&2
}


if [[ "${BIGIN_ENABLE}" == "true" ]]; then
  ZOHO_TOKEN="$(get_zoho_access_token || true)"
  if [[ -n "${ZOHO_TOKEN}" ]]; then
    load_bigin_companies "${ZOHO_TOKEN}" || true
    load_bigin_platinum_support "${ZOHO_TOKEN}" || true
  else
    echo "ℹ️  Bigin enrichment disabled (missing Zoho secrets or token could not be obtained)." >&2
  fi
fi

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
is_version_token() { [[ "$1" =~ ^[0-9]{2}\.[0-9] ]]; }

is_preinstalled_app() {
  case "$1" in kali|homeassistant|omv) return 0 ;; *) return 1 ;; esac
}

split_desktop_tail() {
  local tail="$1"
  local variant="$tail" app=""

  case "$tail" in
    *-backported-mesa)
      variant="${tail%-backported-mesa}"
      app="backported-mesa"
      ;;
    *-ufs)
      variant="${tail%-ufs}"
      app="ufs"
      ;;
  esac

  # An image suffix that a reusable board filters on (app: in reusable.yml).
  # It can come before or after other suffixes (gnome-gb10-crypt,
  # gnome-crypt-gb10): remove only the marker from the variant.
  if [[ -z "$app" && "$tail" == *-* ]]; then
    local -a toks=() rest=()
    local tok
    IFS='-' read -r -a toks <<<"$tail"
    for tok in "${toks[@]:1}"; do
      if [[ -z "$app" && -n "${MARKER_APPS[$tok]:-}" ]]; then app="$tok"; else rest+=("$tok"); fi
    done
    if [[ -n "$app" ]]; then
      variant="${toks[0]}"
      for tok in "${rest[@]}"; do variant+="-${tok}"; done
    fi
  fi

  printf '%s\n' "$variant" "$app"
}

strip_img_ext() {
  sed -E 's/(\.img(\.(xz|zst|gz))?|\.iso|\.tar\.(xz|zst|gz))$//' <<<"$1"
}

extract_file_extension() {
  local n="$1"

  # U-Boot ROM artifacts
  #   ...minimal.u-boot.rom.xz  -> u-boot.rom.xz
  #   ...minimal.u-boot.rom     -> u-boot.rom
  if [[ "$n" == *".u-boot.rom" ]] || [[ "$n" == *".u-boot.rom."* ]]; then
    if [[ "$n" == *".u-boot.rom."* ]]; then
      echo "u-boot.rom.${n##*.u-boot.rom.}"
    else
      echo "u-boot.rom"
    fi
    return
  fi

  # U-Boot BIN artifacts
  #   ...minimal.u-boot.bin.xz  -> u-boot.bin.xz
  #   ...minimal.u-boot.bin     -> u-boot.bin
  if [[ "$n" == *".u-boot.bin" ]] || [[ "$n" == *".u-boot.bin."* ]]; then
    if [[ "$n" == *".u-boot.bin."* ]]; then
      echo "u-boot.bin.${n##*.u-boot.bin.}"
    else
      echo "u-boot.bin"
    fi
    return
  fi

  # LK bootloader artifacts
  #   ...minimal.lk.bin.xz  -> lk.bin.xz
  #   ...minimal.lk.bin     -> lk.bin
  if [[ "$n" == *".lk.bin" ]] || [[ "$n" == *".lk.bin."* ]]; then
    if [[ "$n" == *".lk.bin."* ]]; then
      echo "lk.bin.${n##*.lk.bin.}"
    else
      echo "lk.bin"
    fi
    return
  fi

  # rootfs images
  if [[ "$n" == *".rootfs.img."* ]]; then
    echo "rootfs.img.${n##*.rootfs.img.}"
    return
  fi

  # fip images
  if [[ "$n" == *".fip.img."* ]]; then
    echo "fip.img.${n##*.fip.img.}"
    return
  fi
  if [[ "$n" == *.fip.img ]]; then
    echo "fip.img"
    return
  fi

  # oowow images
  if [[ "$n" == *".oowow.img."* ]]; then
    echo "oowow.img.${n##*.oowow.img.}"
    return
  fi

  # boot payload images:
  #   ...desktop.boot_sm8250-xiaomi-elish-boe.img.xz  -> boe.img.xz
  #   ...desktop.boot_recovery.img.xz                 -> recovery.img.xz
  if [[ "$n" == *".boot_"*".img."* ]]; then
    local after_boot="${n#*.boot_}"          # after ".boot_"
    local boot_stem="${after_boot%%.img.*}"  # before ".img."
    local flavor="$boot_stem"

    # if it's boot_sm8250-...-boe, take last '-' token
    [[ "$boot_stem" == *-* ]] && flavor="${boot_stem##*-}"

    echo "${flavor}.img.${n##*.img.}"
    return
  fi

  # companion files exported next to the image:
  #   ...minimal.bl2.img.xz  -> bl2.img.xz
  #   ...minimal.fip.bin.xz  -> fip.bin.xz
  if [[ "$n" =~ \.([a-z][a-z0-9-]*)\.(img|bin)(\.(xz|gz|zst))?$ ]]; then
    echo "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}${BASH_REMATCH[3]}"
    return
  fi

  # qcow2 (or other img.*) -> canonical img.<rest>
  if [[ "$n" == *".img."* ]]; then
    echo "img.${n##*.img.}"
    return
  fi

  # plain .img
  if [[ "$n" == *.img ]]; then
    echo "img"
    return
  fi

  # hyperv cloud images: minimal.hyperv.zip.xz -> hyperv.zip.xz
  if [[ "$n" == *".hyperv.zip."* ]]; then
    echo "hyperv.zip.${n##*.hyperv.zip.}"
    return
  fi
  if [[ "$n" == *.hyperv.zip ]]; then
    echo "hyperv.zip"
    return
  fi

  # live ISO images (UEFI cloud): shipped uncompressed -> iso
  if [[ "$n" == *.iso ]]; then
    echo "iso"
    return
  fi

  # tar archives (e.g. Arduino UNO Q images): *.tar.xz / *.tar.gz / *.tar.zst
  if [[ "$n" == *.tar.xz ]]; then
    echo "tar.xz"
    return
  fi
  if [[ "$n" == *.tar.gz ]]; then
    echo "tar.gz"
    return
  fi
  if [[ "$n" == *.tar.zst ]]; then
    echo "tar.zst"
    return
  fi

  # fallback
  echo "${n##*.}"
}

get_download_repository() {
  local url="$1"
  if [[ "$url" == https://github.com/armbian/* ]]; then
    awk -F/ '{print $5}' <<<"$url"
  elif [[ "$url" == https://dl.armbian.com/* ]]; then
    awk -F/ '{print $5}' <<<"$url"
  elif [[ "$url" == https://dl.armbian.com/* ]]; then
    awk -F/ '{print $5}' <<<"$url"
  else
    echo ""
  fi
}

# -----------------------------------------------------------------------------
# Load exposed patterns once (skip blanks/comments)
# -----------------------------------------------------------------------------
EXPOSED_MAP_FILE="${OS_DIR}/exposed.map"

# exposed.map lists images by their .img.xz name, so only the .xz can ever be
# promoted - which is why none of the ISOs on the download pages are flagged,
# even when the same image is recommended.
#
# Compare stems instead: drop the format suffix from both the pattern and the
# candidate. Only .img.xz and .iso are stripped, so those two are the formats a
# single exposed.map entry can promote; .img.qcow2, .hyperv.zip.xz and the
# variant-specific ones (oowow, recovery, fip...) keep their suffix, fail the
# anchored match, and stay unpromoted unless someone lists them deliberately.
#
# The suffix is also what terminates these unanchored patterns, so removing it
# without anchoring would let '..._minimal' match '..._minimal_something' -
# hence the '$' the stripped patterns end with.
IMAGE_FORMAT_SUFFIX_RE='\.(img\.xz|iso)$'

EXPOSED_MAP_MATCH_FILE="$(mktemp)"
trap '{ rm -f -- "$EXPOSED_MAP_MATCH_FILE"; }' EXIT
sed -E "s#${IMAGE_FORMAT_SUFFIX_RE}#\$#" "$EXPOSED_MAP_FILE" > "$EXPOSED_MAP_MATCH_FILE"

is_promoted_candidate() {
  local candidate="$1"
  # strip the format suffix so the stem is what gets matched
  candidate="$(sed -E "s#${IMAGE_FORMAT_SUFFIX_RE}##" <<<"$candidate")"
  grep -Eq -f "$EXPOSED_MAP_MATCH_FILE" <<<"$candidate"
}

is_promoted() {
  local image_name="$1" board_slug="$2" url="$3"

  # Never promote trunk builds unless from community
  [[ "$image_name" == *trunk* && "$image_name" != Armbian_community*trunk* ]] && return 1

  local rel_dl="${url#https://dl.armbian.com/}"
  local rel_cache="${url#https://cache.armbian.com/artifacts/}"
  local rel_github="${url#https://github.com/armbian/}"

  local c
  for c in \
    "$image_name" \
    "${board_slug}/archive/${image_name}" \
    "$rel_dl" \
    "$rel_cache" \
    "$rel_github"
  do
    [[ "$c" == "$url" ]] && continue
    if is_promoted_candidate "$c"; then
      return 0
    fi
  done

  return 1
}

# -----------------------------------------------------------------------------
# Parse image filename
# -----------------------------------------------------------------------------
parse_image_name() {
  local name="$1"
  IFS="_" read -r -a p <<<"$name"

  local ver="" board="" distro="" branch="" kernel="" tail=""
  local variant="server" app="" storage=""
  local desktop_variant="" desktop_app=""

  if is_version_token "${p[1]:-}"; then
    ver="${p[1]}"; board="${p[2]}"; distro="${p[3]}"
    branch="${p[4]}"; kernel="${p[5]}"; tail="${p[6]:-}"
  else
    ver="${p[2]}"; board="${p[3]}"; distro="${p[4]}"
    branch="${p[5]}"; kernel="${p[6]}"; tail="${p[7]:-}"
  fi

  if [[ "$kernel" == *-* ]]; then
    # Use longest match from left (`##*-`) so that kernel fields with
    # rc / beta / snapshot markers in the middle still pick up the
    # *last* dash-separated token. Examples:
    #   6.19.0-rc5-omv   → "omv"   (not "rc5-omv", which the shortest
    #                               match would produce and which then
    #                               fails the whole-string
    #                               is_preinstalled_app case match)
    #   6.6.62-omv       → "omv"
    #   6.6.62-current   → "current" (not a preinstalled app, no ufs,
    #                                 app stays empty)
    #   6.19.0-rc5-ufs   → "ufs"
    suffix="$(strip_img_ext "${kernel##*-}")"
    if is_preinstalled_app "$suffix"; then
      app="$suffix"
    else
      [[ "$suffix" == "ufs" ]] && app="ufs"
      # A marker suffix can come before other suffixes (7.3.11-gb10-crypt).
      local -a ktoks=()
      local ktok
      IFS='-' read -r -a ktoks <<<"$(strip_img_ext "$kernel")"
      for ktok in "${ktoks[@]:1}"; do
        if [[ -n "${MARKER_APPS[$ktok]:-}" ]]; then app="$ktok"; break; fi
      done
    fi
  fi

  [[ "$tail" == minimal* ]] && variant="minimal"
  if [[ "$name" == *_desktop* ]]; then
    mapfile -t desktop_parts < <(split_desktop_tail "$tail")
    desktop_variant="${desktop_parts[0]:-$tail}"
    desktop_app="${desktop_parts[1]:-}"
    variant="$desktop_variant"
    app="$desktop_app"
  fi

  printf '%s\n' "$ver" "$board" "$distro" "$branch" "$variant" "$app" "$storage"
}

# -----------------------------------------------------------------------------
# Build feeds (NO .txt files)
# -----------------------------------------------------------------------------
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"; rm -f "$MISSING_META_FILE"' EXIT
feed="$tmpdir/feed.txt"

echo "▶ Building feeds…" >&2

# Mirror feed
rsync --recursive --list-only "${SOURCE_OF_TRUTH}/dl/" |
awk '
{
  size=$2; gsub(/[.,]/,"",size)
  url="https://dl.armbian.com/" $5
  if (url ~ /\/[^\/]+\/archive\/Armbian/ &&
      url !~ /\.txt$/ &&
      url !~ /\.(asc|sha|torrent)$/ &&
      url !~ /(homeassistant|kali|omv)/) {
    dt=$3 "T" $4 "Z"; gsub("/", "-", dt)
    print size "|" url "|" dt
  }
}' >"$tmpdir/a.txt"

# A mirror in mid-sync returns a short listing with exit code 0.
# Stop when the listing has much fewer boards than the published index.
# Set MIRROR_BOARD_CHECK=no to skip the check.
PREVIOUS_INDEX_URL="${PREVIOUS_INDEX_URL:-https://github.armbian.com/armbian-images.json}"
MIRROR_BOARD_MIN_PERCENT="${MIRROR_BOARD_MIN_PERCENT:-95}"
if [[ "${MIRROR_BOARD_CHECK:-yes}" == "yes" ]]; then
  awk -F'|' '{split($2, u, "/"); print u[4]}' "$tmpdir/a.txt" | LC_ALL=C sort -u >"$tmpdir/mirror-boards.txt"
  if curl -fsSL --retry 3 --connect-timeout 10 --max-time 120 "$PREVIOUS_INDEX_URL" -o "$tmpdir/previous.json" &&
    jq -r '.assets[].file_url | select(test("^https://dl\\.armbian\\.com/[^/]+/archive/")) | split("/")[3]' \
      "$tmpdir/previous.json" | LC_ALL=C sort -u >"$tmpdir/previous-boards.txt"; then
    mirror_count="$(wc -l <"$tmpdir/mirror-boards.txt")"
    previous_count="$(wc -l <"$tmpdir/previous-boards.txt")"
    echo "  - Mirror boards: ${mirror_count}, published index: ${previous_count}" >&2
    if (( mirror_count * 100 < previous_count * MIRROR_BOARD_MIN_PERCENT )); then
      echo "ERROR: ${SOURCE_OF_TRUTH} lists ${mirror_count} boards, the published index has ${previous_count}." >&2
      echo "ERROR: The mirror is incomplete or in mid-sync. Boards not on the mirror:" >&2
      LC_ALL=C comm -13 "$tmpdir/mirror-boards.txt" "$tmpdir/previous-boards.txt" | sed 's/^/    /' >&2
      exit 1
    fi
  else
    echo "WARNING: cannot read ${PREVIOUS_INDEX_URL}; mirror board check skipped" >&2
  fi
fi

# GitHub feed
# community  -> community images
# ci         -> nightly (trunk) images   (moved here from armbian/os)
# distribution -> stable release images
: >"$tmpdir/bcd.txt"
for repo in community ci distribution; do
  tag=""
  if [[ "$repo" == "ci" ]]; then
    # armbian/ci holds X.Y.Z-trunk.N nightlies AND clean X.Y.Z stable version
    # markers (which carry no image assets). Its GitHub "latest" is frequently
    # one of those stable markers, so `gh release view` with no tag reads a
    # 0-asset release and the nightly feed comes out EMPTY. Resolve the highest
    # promoted (non-pre-release) -trunk.N tag that actually has assets instead.
    #
    # The --jq filter runs per page, so it only ever *filters* - it prints every
    # matching tag and the ordering is done once, afterwards, over all pages.
    # Picking a maximum inside the filter would yield one winner per page.
    #
    # sort -V, not the trunk ordinal: comparing only N makes 26.10.0-trunk.100
    # look newer than 26.11.0-trunk.19. Version sort compares major, minor,
    # patch and then the ordinal, matching the -v:refname ordering used
    # elsewhere. The pattern is anchored so only exact X.Y.Z-trunk.N qualifies.
    tag="$(gh api --paginate "repos/armbian/$repo/releases" --jq '
      .[]
      | select((.tag_name | test("^[0-9]+[.][0-9]+[.][0-9]+-trunk[.][0-9]+$"))
               and (.prerelease == false)
               and ((.assets | length) > 0))
      | .tag_name' | sort -V | tail -n1)"
    if [[ -z "$tag" ]]; then
      # Falling through would call `gh release view` with no tag, which is the
      # very thing this block exists to avoid: it resolves to "latest" and can
      # feed stable assets into the nightly section.
      echo "WARNING: no armbian/$repo -trunk.N release with assets found; skipping nightly feed" >&2
      continue
    fi
    echo "Nightly feed: using armbian/$repo release $tag" >&2
  fi
  gh release view ${tag:+"$tag"} --json assets --repo "github.com/armbian/$repo" |
  jq -r '.assets[]
    | select(.url | test("\\.txt($|\\?)") | not)
    | select(.url | test("\\.(asc|sha|torrent)($|\\?)") | not)
    | "\(.size)|\(.url)|\(.createdAt)"' >>"$tmpdir/bcd.txt"
done

cat "$tmpdir/a.txt" "$tmpdir/bcd.txt" >"$feed"

# -----------------------------------------------------------------------------
# JSON generation
# -----------------------------------------------------------------------------
{
  echo '"board_slug"|"board_name"|"board_vendor"|"board_support"|"board_introduced"|"company_name"|"company_website"|"company_logo"|"board_pinout"|"board_schematic"|"board_instructions"|"armbian_version"|"file_url"|"file_url_asc"|"file_url_sha"|"file_url_torrent"|"redi_url"|"redi_url_asc"|"redi_url_sha"|"redi_url_torrent"|"file_size"|"file_date"|"distro"|"branch"|"variant"|"file_application"|"promoted"|"download_repository"|"file_extension"|"file_companion"|"kernel_version"|"platinum"|"platinum_expired"|"platinum_until"'

  while IFS="|" read -r SIZE URL DATE; do
    IMAGE_SIZE="${SIZE//[.,]/}"
    IMAGE_NAME="${URL##*/}"

    mapfile -t p < <(parse_image_name "$IMAGE_NAME")
    VER="${p[0]:-}"; BOARD="${p[1]:-}"; DISTRO="${p[2]:-}"; BRANCH="${p[3]:-}"
    VARIANT="${p[4]:-server}"; APP="${p[5]:-}"; STORAGE="${p[6]:-}"

    # Extract kernel version by splitting filename and getting the appropriate field
    # Standard: Armbian_24.11.1_Board_Distro_Branch_Kernel_... (kernel at index 5)
    # Community: Armbian_community_Version_Board_Distro_Branch_Kernel_... (kernel at index 6)
    KERNEL_VERSION=""
    IFS='_' read -r -a f <<< "$IMAGE_NAME"
    if [[ "${f[1]:-}" =~ ^[0-9]+\.[0-9] ]]; then
      # Version token at position 1 (standard images)
      KERNEL_VERSION="${f[5]:-}"
    else
      # Version token at position 2 (community images with prefix)
      KERNEL_VERSION="${f[6]:-}"
    fi
    # Strip any suffixes: variants (e.g., "6.6.62-gnome" -> "6.6.62")
    # and file extensions (e.g., "6.6.62.img.xz" -> "6.6.62")
    KERNEL_VERSION="${KERNEL_VERSION%%-*}"
    # Strip .img* suffix only if present (doesn't affect version numbers with dots)
    KERNEL_VERSION="${KERNEL_VERSION%.img*}"

    [[ -z "$BOARD" ]] && continue
    BOARD_SLUG="${BOARD,,}"

    # Skip end-of-support boards
    [[ "${BOARD_SUPPORT_MAP[$BOARD_SLUG]:-}" == "eos" ]] && continue

    REPO="$(get_download_repository "$URL")"
    [[ -z "$REPO" ]] && continue

    # Nightly (trunk) images now release under armbian/ci (moved from armbian/os);
    # they are served under the dl.armbian.com nightly/ path.
    PREFIX=""; [[ "$REPO" == "ci" ]] && PREFIX="nightly/"

    BASE_EXT="$(extract_file_extension "$IMAGE_NAME")"
    if [[ -n "$STORAGE" ]]; then
      FILE_EXTENSION="${STORAGE}.${BASE_EXT}"
    else
      FILE_EXTENSION="$BASE_EXT"
    fi

    APP_SUFFIX=""; [[ -n "$APP" ]] && APP_SUFFIX="-${APP}"

    # REDI URL "branch segment" is derived from artifact type (qcow2 => cloud)
    REDI_BRANCH="$BRANCH"
    REDI_VARIANT="$VARIANT${APP_SUFFIX}"

    # Boot "flavor" suffix comes from FILE_EXTENSION like "boe.img.xz"
    BOOT_SUFFIX=""
    case "$FILE_EXTENSION" in
      *.img|*.img.*)
        BOOT_SUFFIX="${FILE_EXTENSION%%.img*}"   # e.g. "boe" from "boe.img.xz"
        ;;
    esac
    # ignore non-boot pseudo prefixes
    case "$BOOT_SUFFIX" in
      ""|img|oowow|fip) BOOT_SUFFIX="";;
    esac
    # Companion binaries take their type as suffix, e.g. "fip" from "fip.bin.xz"
    case "$FILE_EXTENSION" in
      u-boot.*|lk.bin*) ;;
      *.bin|*.bin.*) BOOT_SUFFIX="${FILE_EXTENSION%%.bin*}";;
    esac

    # Companion type of files shipped next to the main image, empty for the image itself
    FILE_COMPANION=""
    case "$FILE_EXTENSION" in
      img|img.*|rootfs.*|oowow.*|burn.*|hyperv.*|iso*|tar.*) ;;
      *.img|*.img.*|*.bin|*.bin.*|u-boot.rom*) FILE_COMPANION="${FILE_EXTENSION%%.*}";;
    esac

    # U-Boot ROM suffix
    UBOOT_ROM_SUFFIX=""
    [[ "$FILE_EXTENSION" == u-boot.rom* ]] && UBOOT_ROM_SUFFIX="u-boot-rom"

    # U-Boot artifacts should show up as "-boot" in REDI_URL
    UBOOT_SUFFIX=""
    if [[ "$FILE_EXTENSION" == u-boot.bin* ]]; then
      UBOOT_SUFFIX="boot"
    fi

    if [[ "$FILE_EXTENSION" == img.qcow2* ]]; then
      REDI_VARIANT="${VARIANT}-qcow2"
    elif [[ "$FILE_EXTENSION" == iso* ]]; then
      REDI_VARIANT="${VARIANT}-iso"
    elif [[ "$FILE_EXTENSION" == hyperv.zip* ]]; then
      REDI_VARIANT="${VARIANT}-hyperv"
    elif [[ "$FILE_EXTENSION" == fip.img* ]]; then
      REDI_VARIANT="${REDI_VARIANT}-fip"
    elif [[ "$FILE_EXTENSION" == lk.bin* ]]; then
      REDI_VARIANT="${REDI_VARIANT}-lk-bin"
    else
      # Append boot flavor for non-cloud images
      [[ -n "$BOOT_SUFFIX" ]] && REDI_VARIANT="${REDI_VARIANT}-${BOOT_SUFFIX}"
      [[ -n "$UBOOT_SUFFIX" ]] && REDI_VARIANT="${REDI_VARIANT}-${UBOOT_SUFFIX}"
      [[ -n "$UBOOT_ROM_SUFFIX" ]] && REDI_VARIANT="${REDI_VARIANT}-${UBOOT_ROM_SUFFIX}"
    fi

    REDI_URL="https://dl.armbian.com/${PREFIX}${BOARD_SLUG}/${DISTRO^}_${REDI_BRANCH}_${REDI_VARIANT}"

    # file_url must remain the original URL (GitHub Releases for community/ci/distribution)
    FILE_URL="$URL"

    if [[ "$URL" == https://github.com/armbian/* ]]; then
      CACHE="https://cache.armbian.com/artifacts/${BOARD_SLUG}/archive/${IMAGE_NAME}"
      ASC="${CACHE}.asc"
      SHA="${CACHE}.sha"
      TOR="${CACHE}.torrent"
    else
      ASC="${URL}.asc"
      SHA="${URL}.sha"
      TOR="${URL}.torrent"
    fi
    PROMOTED=false
    if is_promoted "$IMAGE_NAME" "$BOARD_SLUG" "$URL"; then
      PROMOTED=true
    fi

    BOARD_VENDOR="${BOARD_VENDOR_MAP[$BOARD_SLUG]:-}"
    BOARD_SUPPORT="${BOARD_SUPPORT_MAP[$BOARD_SLUG]:-}"
    COMPANY_KEY="${BOARD_VENDOR,,}"
    C_NAME=""
    C_WEB=""
    if [[ -n "$COMPANY_KEY" ]]; then
      C_NAME="${COMPANY_NAME_BY_SLUG[$COMPANY_KEY]:-}"
      C_WEB="${COMPANY_WEBSITE_BY_SLUG[$COMPANY_KEY]:-}"
    fi

    C_LOGO=""
    if [[ -n "$BOARD_VENDOR" ]]; then
      C_LOGO="https://cache.armbian.com/images/vendors/150/${BOARD_VENDOR}.png"
    fi

    B_PINOUT="$(asset_url board-pinouts "$BOARD_SLUG" png)"
    B_SCHEMATIC="$(asset_url board-schematics "$BOARD_SLUG" pdf)"
    B_INSTRUCTIONS="$(asset_url board-instructions "$BOARD_SLUG" md)"

    PLAT_UNTIL="${PLATINUM_UNTIL_BY_BOARD[$BOARD_SLUG]:-}"

    PLAT="false"
    PLAT_EXPIRED="false"
    if [[ -n "$PLAT_UNTIL" ]]; then
      if [[ "$PLAT_UNTIL" < "$TODAY_UTC" ]]; then
        PLAT="false"
        PLAT_EXPIRED="true"
      else
        PLAT="true"
        PLAT_EXPIRED="false"
      fi
    fi
    # An image that an exclusive reusable board claims (app: + exclusive: true)
    # shows only on that board, not on its base board.
    if [[ -z "${HIDDEN_BOARDS[$BOARD_SLUG]:-}" && -z "${EXCLUSIVE_APPS[${BOARD_SLUG}|${APP}]:-}" ]]; then
      echo "${BOARD_SLUG}|${BOARD_NAME_MAP[$BOARD_SLUG]:-}|${BOARD_VENDOR}|${BOARD_SUPPORT}|${BOARD_INTRODUCED_MAP[$BOARD_SLUG]:-}|${C_NAME}|${C_WEB}|${C_LOGO}|${B_PINOUT}|${B_SCHEMATIC}|${B_INSTRUCTIONS}|${VER}|${FILE_URL}|${ASC}|${SHA}|${TOR}|${REDI_URL}|${REDI_URL}.asc|${REDI_URL}.sha|${REDI_URL}.torrent|${IMAGE_SIZE}|${DATE}|${DISTRO}|${BRANCH}|${VARIANT}|${APP}|${PROMOTED}|${REPO}|${FILE_EXTENSION}|${FILE_COMPANION}|${KERNEL_VERSION}|${PLAT}|${PLAT_EXPIRED}|${PLAT_UNTIL}"
    fi

    # Check if this board is used by any reusable boards
    for reusable_slug in "${!REUSABLE_BOARD_USES[@]}"; do
      base_slug="${REUSABLE_BOARD_USES[$reusable_slug]}"

      # Match if this board is the base board
      if [[ "$BOARD_SLUG" == "$base_slug" ]]; then
        branch_filter="${REUSABLE_BOARD_BRANCH[$reusable_slug]:-}"
        ext_filter="${REUSABLE_BOARD_EXT[$reusable_slug]:-}"
        app_filter="${REUSABLE_BOARD_APP[$reusable_slug]:-}"

        # Apply the image suffix filter. Without one, skip the images that an
        # exclusive reusable board claims.
        if [[ -n "$app_filter" ]]; then
          [[ "$APP" == "$app_filter" ]] || continue
        elif [[ -n "${EXCLUSIVE_APPS[${base_slug}|${APP}]:-}" ]]; then
          continue
        fi

        # Apply branch filter if specified. Accepts a comma-separated list
        # (e.g. "current,vendor") — include the image if its branch is any of
        # them. A single value keeps its original exact-match behaviour.
        if [[ -n "$branch_filter" && ",${branch_filter//[[:space:]]/}," != *",${BRANCH},"* ]]; then
          continue
        fi

        # Apply file extension filter if specified. Accepts a comma-separated
        # list (e.g. "img.xz,iso"), as the branch filter does.
        if [[ -n "$ext_filter" ]]; then
          # Remove leading dots for matching
          ext_filter=",${ext_filter//[[:space:]]/},"
          ext_filter="${ext_filter//,./,}"
          current_ext="${FILE_EXTENSION#.}"
          if [[ "$ext_filter" != *",${current_ext},"* ]]; then
            continue
          fi
        fi

        # Get reusable board metadata
        reusable_meta="${REUSABLE_BOARD_META[$reusable_slug]}"
        IFS='|' read -r reusable_name reusable_vendor reusable_support <<< "$reusable_meta"

        # Use reusable board's vendor for company lookup
        reusable_company_key="${reusable_vendor,,}"
        reusable_c_name=""
        reusable_c_web=""
        if [[ -n "$reusable_company_key" ]]; then
          reusable_c_name="${COMPANY_NAME_BY_SLUG[$reusable_company_key]:-}"
          reusable_c_web="${COMPANY_WEBSITE_BY_SLUG[$reusable_company_key]:-}"
        fi

        reusable_c_logo=""
        if [[ -n "$reusable_vendor" ]]; then
          reusable_c_logo="https://cache.armbian.com/images/vendors/150/${reusable_vendor}.png"
        fi

        reusable_pinout="$(asset_url board-pinouts "$reusable_slug" png)"
        reusable_schematic="$(asset_url board-schematics "$reusable_slug" pdf)"
        reusable_instructions="$(asset_url board-instructions "$reusable_slug" md)"

        # Get platinum support for reusable board
        reusable_plat_until="${PLATINUM_UNTIL_BY_BOARD[$reusable_slug]:-}"
        reusable_plat="false"
        reusable_plat_expired="false"
        if [[ -n "$reusable_plat_until" ]]; then
          if [[ "$reusable_plat_until" < "$TODAY_UTC" ]]; then
            reusable_plat="false"
            reusable_plat_expired="true"
          else
            reusable_plat="true"
            reusable_plat_expired="false"
          fi
        fi

        # Update REDI URL with reusable board slug
        reusable_redi_url="https://dl.armbian.com/${PREFIX}${reusable_slug}/${DISTRO^}_${REDI_BRANCH}_${REDI_VARIANT}"

        # Update cache URLs for GitHub releases
        reusable_asc="$ASC"
        reusable_sha="$SHA"
        reusable_tor="$TOR"
        if [[ "$URL" == https://github.com/armbian/* ]]; then
          reusable_cache="https://cache.armbian.com/artifacts/${reusable_slug}/archive/${IMAGE_NAME}"
          reusable_asc="${reusable_cache}.asc"
          reusable_sha="${reusable_cache}.sha"
          reusable_tor="${reusable_cache}.torrent"
        fi

        # Check if reusable board image should be promoted
        reusable_promoted=false
        if is_promoted "$IMAGE_NAME" "$reusable_slug" "$URL"; then
          reusable_promoted=true
        fi

        # Skip end-of-support reusable boards
        if [[ "${reusable_support,,}" == "eos" ]]; then
          continue
        fi

        # Output for reusable board
        echo "${reusable_slug}|${reusable_name}|${reusable_vendor}|${reusable_support}|${BOARD_INTRODUCED_MAP[$reusable_slug]:-}|${reusable_c_name}|${reusable_c_web}|${reusable_c_logo}|${reusable_pinout}|${reusable_schematic}|${reusable_instructions}|${VER}|${FILE_URL}|${reusable_asc}|${reusable_sha}|${reusable_tor}|${reusable_redi_url}|${reusable_redi_url}.asc|${reusable_redi_url}.sha|${reusable_redi_url}.torrent|${IMAGE_SIZE}|${DATE}|${DISTRO}|${BRANCH}|${VARIANT}|${APP}|${reusable_promoted}|${REPO}|${FILE_EXTENSION}|${FILE_COMPANION}|${KERNEL_VERSION}|${reusable_plat}|${reusable_plat_expired}|${reusable_plat_until}"
      fi
    done
  done <"$feed"

} | jc --csv | jq '{assets:.}' >"$OUT"

# -----------------------------------------------------------------------------
# Merge third-party manifests
# -----------------------------------------------------------------------------
# Each entry in THIRD_PARTY_FILE points at an external `armbian-images.json`
# (already in canonical schema). Their `.assets` arrays are concatenated
# onto $OUT — no enrichment or row rewriting is done. Failures are logged
# but do not abort the run.
if [[ -f "$THIRD_PARTY_FILE" ]]; then
  echo "▶ Merging third-party manifests from ${THIRD_PARTY_FILE}…" >&2

  added_total=0
  while IFS= read -r src; do
    src="${src#"${src%%[![:space:]]*}"}"  # ltrim
    src="${src%"${src##*[![:space:]]}"}"  # rtrim
    [[ -z "$src" ]] && continue

    if [[ "$src" == http://* || "$src" == https://* ]]; then
      url="$src"
    else
      url="https://github.com/${src}/releases/latest/download/armbian-images.json"
    fi

    echo "  - ${src} → ${url}" >&2

    tp_json="$(mktemp)"
    if ! curl -fsSL --retry 3 --connect-timeout 10 "$url" -o "$tp_json"; then
      echo "    WARNING: failed to fetch ${url}, skipping" >&2
      rm -f "$tp_json"
      continue
    fi

    if ! jq -e '.assets | type == "array"' "$tp_json" >/dev/null 2>&1; then
      echo "    WARNING: ${url} is not in the expected schema (.assets array missing), skipping" >&2
      rm -f "$tp_json"
      continue
    fi

    added="$(jq '.assets | length' "$tp_json")"
    jq -s '{assets: (.[0].assets + .[1].assets)}' "$OUT" "$tp_json" > "${OUT}.merged"
    mv "${OUT}.merged" "$OUT"
    added_total=$((added_total + added))
    echo "    + ${added} assets" >&2
    rm -f "$tp_json"
  done < <(
    python3 -c "
import yaml, sys
try:
    with open('$THIRD_PARTY_FILE') as f:
        data = yaml.safe_load(f) or {}
    for src in (data.get('sources') or []):
        if src is not None and str(src).strip():
            print(str(src).strip())
except Exception as e:
    sys.stderr.write(f'Error loading third-party.yml: {e}\n')
" 2>/dev/null || true
  )

  echo "  - Third-party assets added: ${added_total}" >&2
else
  echo "ℹ️  Third-party source list not found: ${THIRD_PARTY_FILE}" >&2
fi

# -----------------------------------------------------------------------------
# Emit warnings for incomplete board metadata (non-fatal)
# -----------------------------------------------------------------------------
if [[ -s "$MISSING_META_FILE" ]]; then
  echo "WARNING: Boards with incomplete metadata detected:" >&2
  sort -u "$MISSING_META_FILE" | while IFS= read -r slug; do
    [[ -z "$slug" ]] && continue
    echo "  - ${slug} (missing BOARD_NAME and/or BOARD_VENDOR)" >&2
  done
fi

echo "✔ Generated $OUT"
echo "✔ Assets: $(jq '.assets | length' "$OUT")"
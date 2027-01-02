#!/usr/bin/env bash
# 同步 boypt/openssh-deb 的最新 release：
#   1. 通过 GitHub API 下载上游 release 中所有匹配的 .tar.gz 资产
#   2. 解压并清除非 deb 文件
#   3. 注入本仓库的 universal-install.sh（重命名为 install.sh）
#   4. 重新打包为同名 .tgz
#   5. 创建/更新本仓库的 GitLab Release，并把 assets 上传到 Generic Package Registry
#
# 依赖：curl、jq、bash、tar、md5sum、sha256sum
set -euo pipefail

# Windows 下 jq 可能输出 CRLF，统一去掉 \r，避免资产名/ID 带尾随回车
jq() {
  command jq "$@" | tr -d '\r'
}

UPSTREAM_REPO="${UPSTREAM_REPO:-boypt/openssh-deb}"
UPSTREAM_REPO="${UPSTREAM_REPO#https://github.com/}"
UPSTREAM_REPO="${UPSTREAM_REPO%.git}"
GITHUB_API_URL="${GITHUB_API_URL:-https://api.github.com}"
GITHUB_API_URL="${GITHUB_API_URL%/}"
GITHUB_DOWNLOAD_PREFIX="${GITHUB_DOWNLOAD_PREFIX:-}"
GITLAB_PACKAGE_NAME="${GITLAB_PACKAGE_NAME:-openssh-deb-repack}"
UNIVERSAL_INSTALL="${UNIVERSAL_INSTALL:-universal-install.sh}"
ASSET_PATTERN="${ASSET_PATTERN:-openssh-v*-*.tar.gz}"
FORCE="${FORCE:-false}"
DRY_RUN="${DRY_RUN:-false}"
UPSTREAM_TAG="${UPSTREAM_TAG:-}"

TARGET_PROJECT_ID="${TARGET_PROJECT_ID:-${CI_PROJECT_ID:-}}"
GITLAB_API_URL="${GITLAB_API_URL:-${CI_API_V4_URL:-}}"
GITLAB_PROJECT_URL="${GITLAB_PROJECT_URL:-${CI_PROJECT_URL:-}}"

if [ ! -f "$UNIVERSAL_INSTALL" ]; then
  echo "ERROR: $UNIVERSAL_INSTALL not found" >&2
  exit 1
fi
bash -n "$UNIVERSAL_INSTALL"

github_api_get() {
  local path="$1"
  local headers=(-H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28")
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  curl -sS --fail-with-body --connect-timeout 30 --max-time 120 "${headers[@]}" "${GITHUB_API_URL}${path}"
}

gitlab_api() {
  local method="$1"
  local url="$2"
  shift 2
  curl -sS --fail-with-body --connect-timeout 30 --max-time 300 --request "$method" "${GITLAB_AUTH[@]}" "$@" "$url"
}

init_gitlab_config() {
  : "${TARGET_PROJECT_ID:?TARGET_PROJECT_ID (or CI_PROJECT_ID) is required}"
  : "${GITLAB_API_URL:?GITLAB_API_URL (or CI_API_V4_URL) is required}"
  GITLAB_API_URL="${GITLAB_API_URL%/}"
  GITLAB_PROJECT_URL="${GITLAB_PROJECT_URL%/}"

  if [ -n "${GITLAB_TOKEN:-}" ]; then
    GITLAB_AUTH=(-H "PRIVATE-TOKEN: ${GITLAB_TOKEN}")
  elif [ -n "${CI_JOB_TOKEN:-}" ]; then
    GITLAB_AUTH=(-H "JOB-TOKEN: ${CI_JOB_TOKEN}")
  else
    echo "ERROR: GITLAB_TOKEN or CI_JOB_TOKEN is required" >&2
    exit 1
  fi

  if [ -z "$GITLAB_PROJECT_URL" ]; then
    GITLAB_PROJECT_URL=$(gitlab_api GET "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}" | jq -r '.web_url')
    GITLAB_PROJECT_URL="${GITLAB_PROJECT_URL%/}"
  fi
}

urlencode() {
  jq -rn --arg v "$1" '$v|@uri'
}

gitlab_release_exists() {
  local tag="$1"
  local encoded_tag code
  encoded_tag=$(urlencode "$tag")
  code=$(curl -sS --connect-timeout 30 --max-time 120 -o /dev/null -w '%{http_code}' "${GITLAB_AUTH[@]}" \
    "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases/${encoded_tag}")
  case "$code" in
    200) return 0 ;;
    404) return 1 ;;
    *)
      echo "ERROR: GitLab API returned HTTP ${code} while checking release ${tag}" >&2
      exit 1
      ;;
  esac
}

delete_gitlab_package_version() {
  local enc_name enc_version ids id
  enc_name=$(urlencode "$GITLAB_PACKAGE_NAME")
  enc_version=$(urlencode "$TAG")
  ids=$(gitlab_api GET "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/packages?package_type=generic&package_name=${enc_name}&package_version=${enc_version}&per_page=100" |
    jq -r --arg v "$TAG" '.[] | select(.version == $v) | .id')
  for id in $ids; do
    gitlab_api DELETE "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/packages/${id}" >/dev/null
  done
}

upload_gitlab_asset() {
  local file="$1"
  local file_name enc_name enc_version enc_file
  file_name=$(basename "$file")
  enc_name=$(urlencode "$GITLAB_PACKAGE_NAME")
  enc_version=$(urlencode "$TAG")
  enc_file=$(urlencode "$file_name")
  curl -sS --fail-with-body --connect-timeout 30 --max-time 600 --request PUT "${GITLAB_AUTH[@]}" \
    --upload-file "$file" \
    "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/packages/generic/${enc_name}/${enc_version}/${enc_file}" \
    >/dev/null
}

build_release_links() {
  local files_json="$1"
  local links='[]'
  local f file_name file_id url
  for f in dist/*.tgz dist/SHA256SUMS; do
    file_name=$(basename "$f")
    file_id=$(printf '%s' "$files_json" | jq -r --arg n "$file_name" '.[] | select(.file_name == $n) | .id' | head -n1)
    if [ -z "$file_id" ] || [ "$file_id" = "null" ]; then
      echo "ERROR: uploaded package file ${file_name} not found in GitLab package registry" >&2
      exit 1
    fi
    url="${GITLAB_PROJECT_URL}/-/package_files/${file_id}/download"
    links=$(printf '%s' "$links" | jq -c --arg n "$file_name" --arg u "$url" \
      '. + [{name: $n, url: $u, link_type: "package"}]')
  done
  printf '%s' "$links"
}

publish_gitlab_release() {
  local enc_name enc_version package_id files_json links_json
  local enc_tag existing_links link_id link payload

  echo "Uploading release assets to GitLab project ${TARGET_PROJECT_ID}..."
  delete_gitlab_package_version
  for f in dist/*.tgz dist/SHA256SUMS; do
    echo "Uploading $(basename "$f")..."
    upload_gitlab_asset "$f"
  done

  enc_name=$(urlencode "$GITLAB_PACKAGE_NAME")
  enc_version=$(urlencode "$TAG")
  package_id=$(gitlab_api GET "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/packages?package_type=generic&package_name=${enc_name}&package_version=${enc_version}&per_page=100" |
    jq -r --arg v "$TAG" '.[] | select(.version == $v) | .id' | head -n1)
  if [ -z "$package_id" ] || [ "$package_id" = "null" ]; then
    echo "ERROR: GitLab package ${GITLAB_PACKAGE_NAME}@${TAG} was not created" >&2
    exit 1
  fi

  files_json=$(gitlab_api GET "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/packages/${package_id}/package_files?per_page=100")
  links_json=$(build_release_links "$files_json")
  enc_tag=$(urlencode "$TAG")

  if gitlab_release_exists "$TAG"; then
    payload=$(jq -n \
      --arg name "$RELEASE_TITLE" \
      --arg description "$(cat release-notes.md)" \
      '{name: $name, description: $description}')
    gitlab_api PUT "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases/${enc_tag}" \
      -H "Content-Type: application/json" --data "$payload" >/dev/null

    existing_links=$(gitlab_api GET "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases/${enc_tag}/assets/links?per_page=100")
    for link_id in $(printf '%s' "$existing_links" | jq -r '.[].id'); do
      gitlab_api DELETE "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases/${enc_tag}/assets/links/${link_id}" >/dev/null
    done
    while IFS= read -r link; do
      [ -n "$link" ] || continue
      gitlab_api POST "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases/${enc_tag}/assets/links" \
        -H "Content-Type: application/json" --data "$link" >/dev/null
    done < <(printf '%s' "$links_json" | jq -c '.[]')
  else
    payload=$(jq -n \
      --arg name "$RELEASE_TITLE" \
      --arg tag "$TAG" \
      --arg ref "${GITLAB_RELEASE_REF:-${CI_DEFAULT_BRANCH:-main}}" \
      --arg description "$(cat release-notes.md)" \
      --argjson links "$links_json" \
      '{name: $name, tag_name: $tag, ref: $ref, description: $description, assets: {links: $links}}')
    gitlab_api POST "${GITLAB_API_URL}/projects/${TARGET_PROJECT_ID}/releases" \
      -H "Content-Type: application/json" --data "$payload" >/dev/null
  fi

  echo "Published ${TAG} to GitLab project ${TARGET_PROJECT_ID}."
}

if [ "$DRY_RUN" != "true" ]; then
  init_gitlab_config
fi

if [ -n "$UPSTREAM_TAG" ]; then
  TAG="$UPSTREAM_TAG"
else
  TAG=$(github_api_get "/repos/${UPSTREAM_REPO}/releases/latest" | jq -r '.tag_name')
fi

if [ -z "$TAG" ] || [ "$TAG" = "null" ]; then
  echo "ERROR: could not resolve upstream release tag" >&2
  exit 1
fi

RELEASE_TITLE="${RELEASE_TITLE:-OpenSSH ${TAG}}"

echo "Upstream: ${UPSTREAM_REPO}@${TAG}"
echo "Pattern:  ${ASSET_PATTERN}"
if [ "$DRY_RUN" = "true" ]; then
  echo "Target:   DRY_RUN"
else
  echo "Target:   GitLab project ${TARGET_PROJECT_ID} (${GITLAB_PROJECT_URL})"
fi

if [ "$DRY_RUN" != "true" ] && gitlab_release_exists "$TAG" && [ "$FORCE" != "true" ]; then
  echo "Release ${TAG} already exists in GitLab project ${TARGET_PROJECT_ID}; nothing to do."
  exit 0
fi

rm -rf upstream work dist
mkdir -p upstream work dist

# 先把上游 release 元数据缓存到 upstream/release.json，供列出/下载资产复用
github_api_get "/repos/${UPSTREAM_REPO}/releases/tags/$(urlencode "$TAG")" > upstream/release.json

mapfile -t ALL_ASSETS < <(jq -r '.assets[].name' upstream/release.json)
ASSETS=()
for asset in "${ALL_ASSETS[@]}"; do
  # shellcheck disable=SC2053
  if [[ "$asset" == $ASSET_PATTERN ]]; then
    ASSETS+=("$asset")
  fi
done

if [ "${#ASSETS[@]}" -eq 0 ]; then
  echo "ERROR: no upstream assets match pattern ${ASSET_PATTERN}" >&2
  exit 1
fi

DOWNLOAD_JOBS="${DOWNLOAD_JOBS:-4}"
if ! [[ "$DOWNLOAD_JOBS" =~ ^[1-9][0-9]*$ ]]; then
  echo "WARNING: invalid DOWNLOAD_JOBS=${DOWNLOAD_JOBS}; using 1" >&2
  DOWNLOAD_JOBS=1
fi
if [ "$DOWNLOAD_JOBS" -gt "${#ASSETS[@]}" ]; then
  DOWNLOAD_JOBS="${#ASSETS[@]}"
fi

declare -A ASSET_URLS=()
for asset in "${ASSETS[@]}"; do
  asset_url=$(jq -r --arg name "$asset" '.assets[] | select(.name == $name) | .browser_download_url' upstream/release.json | head -n1)
  if [ -z "$asset_url" ] || [ "$asset_url" = "null" ]; then
    echo "ERROR: no download URL for upstream asset ${asset}" >&2
    exit 1
  fi
  if [ -n "$GITHUB_DOWNLOAD_PREFIX" ]; then
    asset_url="${GITHUB_DOWNLOAD_PREFIX%/}/${asset_url}"
  fi
  ASSET_URLS["$asset"]="$asset_url"
done

download_asset() {
  local asset="$1"
  local asset_url="$2"
  local ok=false attempt
  for attempt in 1 2 3; do
    rm -f "upstream/${asset}"
    if curl -sS --fail-with-body -L \
      --connect-timeout 30 --max-time 900 --speed-time 60 --speed-limit 1024 \
      --retry 3 --retry-delay 3 \
      -o "upstream/${asset}" \
      "$asset_url" &&
      [ -s "upstream/${asset}" ]; then
      ok=true
      break
    fi
    echo "WARNING: download failed for ${asset} (attempt ${attempt}/3)" >&2
    sleep 3
  done
  if [ "$ok" != "true" ]; then
    echo "WARNING: could not download ${asset}; skipping" >&2
    rm -f "upstream/${asset}"
    return 1
  fi
  return 0
}

echo "Downloading ${#ASSETS[@]} assets with concurrency ${DOWNLOAD_JOBS}..."
running=0
for asset in "${ASSETS[@]}"; do
  echo "Downloading ${asset}..."
  download_asset "$asset" "${ASSET_URLS[$asset]}" &
  running=$((running + 1))
  if [ "$running" -ge "$DOWNLOAD_JOBS" ]; then
    wait -n || true
    running=$((running - 1))
  fi
done
while [ "$running" -gt 0 ]; do
  wait -n || true
  running=$((running - 1))
done

found=0
for archive in upstream/*.tar.gz; do
  [ -f "$archive" ] || continue

  name=$(basename "$archive" .tar.gz)
  echo "Building ${name}.tgz from ${archive}..."

  if [ ! -s "$archive" ] || ! tar -tzf "$archive" >/dev/null 2>&1; then
    echo "ERROR: invalid archive: ${archive}" >&2
    exit 1
  fi

  tmp=$(mktemp -d)
  tar -xzf "$archive" -C "$tmp"
  if [ -d "$tmp/$name" ]; then
    src="$tmp/$name"
  else
    # 上游有的版本没有顶层目录，deb 直接在包根目录
    src=$(find "$tmp" -mindepth 1 -maxdepth 1 -type d -print -quit)
    if [ -z "$src" ]; then
      src="$tmp"
    fi
  fi
  if [ ! -d "$src" ]; then
    echo "ERROR: cannot find payload directory in ${archive}" >&2
    exit 1
  fi

  mkdir -p "work/$name"
  cp -a "$src"/. "work/$name"/
  rm -rf "$tmp"

  # 只保留 deb，移除上游自带的 install.sh 等杂项
  find "work/$name" -mindepth 1 -maxdepth 1 ! -name '*.deb' -exec rm -rf {} +

  count=$(find "work/$name" -maxdepth 1 -name '*.deb' | wc -l | tr -d ' ')
  if [ "$count" -eq 0 ]; then
    echo "ERROR: ${name} contains no deb files" >&2
    exit 1
  fi
  if [ "$count" -ne 5 ]; then
    echo "WARNING: ${name} contains ${count} deb files (expected 5)" >&2
  fi

  cp "$UNIVERSAL_INSTALL" "work/$name/install.sh"
  chmod 755 "work/$name/install.sh"
  bash -n "work/$name/install.sh"

  expected_md5=$(md5sum "$UNIVERSAL_INSTALL" | awk '{print $1}')
  actual_md5=$(md5sum "work/$name/install.sh" | awk '{print $1}')
  if [ "$expected_md5" != "$actual_md5" ]; then
    echo "ERROR: install.sh md5 mismatch in ${name}" >&2
    exit 1
  fi

  tar -czf "dist/${name}.tgz" -C work "$name"
  found=$((found + 1))
done

if [ "$found" -eq 0 ]; then
  echo "ERROR: no packages were built" >&2
  exit 1
fi

cd dist
: > SHA256SUMS
for f in *.tgz; do
  hash=$(sha256sum "$f" | awk '{print $1}')
  echo "${hash}  ${f}" >> SHA256SUMS
done
cd ..

{
  echo "## Upstream"
  echo ""
  echo "- Repository: \`${UPSTREAM_REPO}\`"
  echo "- Release: \`${TAG}\`"
  echo ""
  echo "## Assets"
  echo ""
  echo "| File | SHA256 |"
  echo "|------|--------|"
  while read -r hash file; do
    echo "| \`${file}\` | \`${hash}\` |"
  done < dist/SHA256SUMS
  echo ""
  echo "Generated by CI. \`universal-install.sh\` has been injected into every tgz."
} > release-notes.md

cat release-notes.md

if [ "$DRY_RUN" = "true" ]; then
  echo "DRY_RUN: built assets in dist/, skipping publish."
  ls -lh dist/
  exit 0
fi

publish_gitlab_release

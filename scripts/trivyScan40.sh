#!/bin/bash
# ArangoDB 4.0+ release: the security checks of the CircleCI nightly packages
# pipeline (jobs security-check-package, security-check-docker-image and the
# gate-trivy-findings command of .circleci/base_nightly_packages.yml, scanning
# with the arangodb/trivy-scan orb 1.7.0), run on the release artifacts in
# stage2. Runs inside the 4.0 build image (jq, curl, tar).
#
#   packages: all TAR.GZ packages (server, client, debug symbols) of one arch
#             are extracted and rootfs-scanned in one pass (Trivy does not look
#             into .tar.gz), then split into one report per package
#   images:   arangodb/<image>-preview:<tag>-<amd64|arm64v8>, as pushed by the
#             release build, named after the image they are published as
#   per item: <name>.trivy.json, <name>.trivy.log (table), <name>.sbom.cdx.json,
#             <name>.sbom.spdx.json - all severities, full package inventory
#   gate:     unwaived findings (vulnerabilities and secrets) at or above
#             FAIL_LEVEL fail the run; waivers come from the source's
#             .circleci/trivy-gate-waivers.json (vulnerabilities only, never
#             secrets). All reports are written before the gate decides.
#
# Environment:
#   PKG_DIR      directory with the arangodb4e-*.tar.gz packages; the package
#                reports are written next to them
#   DOCKER_DIR   directory for the image reports
#   VERSION      ArangoDB version (as in the package names), e.g. 4.0.0-beta.1
#   DOCKER_TAG   image tag, e.g. 4.0.0-beta.1
#   IMAGES       images to scan, e.g. "core client-tools core-fips" (may be empty)
#   IMAGE_REPO   registry prefix of the scanned images (default "arangodb/")
#   WAIVERS      waiver file (default: none, gate on raw findings)
#   FAIL_LEVEL   NONE | LOW | MEDIUM | HIGH | CRITICAL | ALL (default HIGH)
#   IMAGE_ARCHES image architectures (default "amd64 arm64v8")

set -euo pipefail

: "${PKG_DIR:?}" "${DOCKER_DIR:?}" "${VERSION:?}" "${DOCKER_TAG:?}"
IMAGES="${IMAGES:-}"
IMAGE_REPO="${IMAGE_REPO:-arangodb/}"
FAIL_LEVEL="${FAIL_LEVEL:-HIGH}"
IMAGE_ARCHES="${IMAGE_ARCHES:-amd64 arm64v8}"
WORK="$(mktemp -d)"
export TRIVY_CACHE_DIR="${WORK}/cache" TRIVY_SKIP_VERSION_CHECK=true
VERDICTS="${WORK}/verdicts"
trap 'rm -rf "${WORK}"' EXIT

# ---------------------------------------------------------------------------
# Trivy as installed by arangodb/trivy-scan@1.7.0: pinned release, the
# release's checksums.txt verified against the pinned digest, the tarball
# against checksums.txt
# ---------------------------------------------------------------------------
TRIVY_VERSION="v0.76.1"
TRIVY_CHECKSUMS_SHA256="885debc41b570179e81af560e5f393a66be29b9ff8c52915674f3eb2304c535d"
DB_FLAGS=(--db-repository "mirror.gcr.io/aquasec/trivy-db:2,public.ecr.aws/aquasecurity/trivy-db:2,ghcr.io/aquasecurity/trivy-db:2"
          --java-db-repository "mirror.gcr.io/aquasec/trivy-java-db:1,public.ecr.aws/aquasecurity/trivy-java-db:1,ghcr.io/aquasecurity/trivy-java-db:1")

install_trivy() {
  local v="${TRIVY_VERSION#v}" arch
  case "$(uname -m)" in
    x86_64|amd64)  arch=64bit ;;
    aarch64|arm64) arch=ARM64 ;;
    *) echo "trivyScan40: unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac
  local asset="trivy_${v}_Linux-${arch}.tar.gz"
  local base="https://github.com/aquasecurity/trivy/releases/download/${TRIVY_VERSION}"
  curl -sSfL --retry 5 --retry-delay 3 --retry-connrefused --max-time 180 -o "${WORK}/trivy.tar.gz" "${base}/${asset}"
  curl -sSfL --retry 5 --retry-delay 3 --retry-connrefused --max-time 30 -o "${WORK}/checksums.txt" "${base}/trivy_${v}_checksums.txt"
  if [ "$(sha256sum "${WORK}/checksums.txt" | cut -d' ' -f1)" != "${TRIVY_CHECKSUMS_SHA256}" ]; then
    echo "ERROR: sha256 mismatch for the Trivy ${TRIVY_VERSION} checksums.txt - refusing to install" >&2
    exit 1
  fi
  local expected
  expected="$(awk -v a="${asset}" '$2 == a {print $1}' "${WORK}/checksums.txt")"
  if [ -z "${expected}" ] || [ "$(sha256sum "${WORK}/trivy.tar.gz" | cut -d' ' -f1)" != "${expected}" ]; then
    echo "ERROR: sha256 mismatch for ${asset} - refusing to install" >&2
    exit 1
  fi
  mkdir -p "${WORK}/bin"
  tar -xzf "${WORK}/trivy.tar.gz" -C "${WORK}/bin" trivy
  export PATH="${WORK}/bin:${PATH}"
  echo "Trivy ${TRIVY_VERSION} installed (sha256 verified)"
  # the database every scan of this run uses, downloaded once and recorded
  local i
  for i in 1 2 3; do
    trivy image --download-db-only --no-progress "${DB_FLAGS[@]}" && break
    [ "$i" = 3 ] && { echo "ERROR: could not download the Trivy database" >&2; exit 1; }
    sleep 10
  done
  trivy version --format json | tee "${WORK}/trivy-version.json"
}

# box-drawing characters to ASCII, as in the nightly (readable in any charset)
to_ascii() {
  sed -e 's/─/-/g' -e 's/│/|/g' \
      -e 's/┌/+/g' -e 's/┬/+/g' -e 's/┐/+/g' \
      -e 's/├/+/g' -e 's/┼/+/g' -e 's/┤/+/g' \
      -e 's/└/+/g' -e 's/┴/+/g' -e 's/┘/+/g' \
      -e 's/═/=/g' -e 's/║/|/g' \
      -e 's/╔/+/g' -e 's/╦/+/g' -e 's/╗/+/g' \
      -e 's/╠/+/g' -e 's/╬/+/g' -e 's/╣/+/g' \
      -e 's/╚/+/g' -e 's/╩/+/g' -e 's/╝/+/g' "$1"
}

STAGE_FAILED=0

# table + CycloneDX + SPDX next to <out>/<name>.trivy.json
render() {
  local json="$1" base="${1%.trivy.json}" err
  if err=$(trivy convert --format table --output "${WORK}/table.txt" "${json}" 2>&1); then
    to_ascii "${WORK}/table.txt" > "${base}.trivy.log"
    [ -s "${base}.trivy.log" ] || echo "No findings (all severities scanned, secret scanning included)." > "${base}.trivy.log"
  else
    echo "WARNING: table render failed for $(basename "${base}"): ${err}" >&2
    echo "ERROR: table render failed - see $(basename "${json}") for the findings." > "${base}.trivy.log"
    STAGE_FAILED=1
  fi
  local s
  for s in "cyclonedx:cdx" "spdx-json:spdx"; do
    if ! err=$(trivy convert --format "${s%%:*}" --output "${base}.sbom.${s##*:}.json" "${json}" 2>&1); then
      echo "WARNING: ${s%%:*} SBOM render failed for $(basename "${base}"): ${err}" >&2
      STAGE_FAILED=1
    fi
  done
  jq -e '.bomFormat == "CycloneDX"' "${base}.sbom.cdx.json" >/dev/null 2>&1 \
    || { echo "ERROR: missing or invalid CycloneDX SBOM for $(basename "${base}")" >&2; STAGE_FAILED=1; }
  jq -e '.spdxVersion' "${base}.sbom.spdx.json" >/dev/null 2>&1 \
    || { echo "ERROR: missing or invalid SPDX SBOM for $(basename "${base}")" >&2; STAGE_FAILED=1; }
}

# expect-targets (substring match on the Targets) and min-targets, as the orb
expect_targets() {
  local report="$1" expect="$2" min="$3" t
  local targets
  targets="$(jq -r '.Results[]?.Target' "${report}")"
  IFS=',' read -ra want <<< "${expect}"
  for t in "${want[@]}"; do
    if ! grep -qF -- "${t}" <<< "${targets}"; then
      echo "ERROR: expected scan target '${t}' not found in $(basename "${report}") - refusing to gate a shrunken surface" >&2
      echo "${targets}" | sed 's/^/  target: /' >&2
      exit 1
    fi
  done
  if [ "$(grep -c . <<< "${targets}")" -lt "${min}" ]; then
    echo "ERROR: fewer than ${min} scan targets in $(basename "${report}")" >&2
    exit 1
  fi
}

# ---------------------------------------------------------------------------
# gate: the gate-trivy-findings command of the nightly, verbatim semantics
# ---------------------------------------------------------------------------
case "${FAIL_LEVEL}" in
  NONE)     GATE="" ;;
  LOW)      GATE="LOW,MEDIUM,HIGH,CRITICAL" ;;
  MEDIUM)   GATE="MEDIUM,HIGH,CRITICAL" ;;
  HIGH)     GATE="HIGH,CRITICAL" ;;
  CRITICAL) GATE="CRITICAL" ;;
  ALL)      GATE="UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL" ;;
  *) echo "ERROR: unknown FAIL_LEVEL '${FAIL_LEVEL}'" >&2; exit 1 ;;
esac
TODAY=$(date -u +%F)
WFILE="${WORK}/waivers.json"
if [ -n "${WAIVERS:-}" ] && [ -f "${WAIVERS}" ]; then
  # validation as in the nightly's prepare-nightly (structure, required keys,
  # windows anchored to "detected"); expired entries only warn
  jq empty "${WAIVERS}" 2>/dev/null || { echo "ERROR: ${WAIVERS} is not valid JSON" >&2; exit 1; }
  PROBLEMS=$(jq -r '
    def isdate: (type == "string") and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$");
    ["id","package","severity","detected","expires","reason","approved-by","class","requires"] as $allowed
    | if (type != "object") or ((.waivers | type) != "array") then "the file must be an object with a waivers array"
      else .waivers | to_entries[] | ("waiver #\(.key + 1)") as $at | .value as $w
        | (($w | keys_unsorted) - $allowed | .[] | "\($at): unknown key \(.)"),
          (if ($w.id // "" | length) > 0 then empty else "\($at): id is required" end),
          (if ($w.reason // "" | length) > 0 then empty else "\($at): reason is required" end),
          (if ($w["approved-by"] // "" | length) > 0 then empty else "\($at): approved-by is required" end),
          (if ($w.detected | isdate) and ($w.expires | isdate) then empty else "\($at): detected and expires must be YYYY-MM-DD" end),
          (if ($w.expires // "") >= ($w.detected // "") then empty else "\($at): expires before detected" end)
      end' "${WAIVERS}")
  if [ -n "${PROBLEMS}" ]; then
    echo "ERROR: ${WAIVERS} failed validation:" >&2
    echo "${PROBLEMS}" | sed 's/^/  /' >&2
    exit 1
  fi
  jq -r --arg today "${TODAY}" '.waivers[] | select(.expires < $today) | "WARNING: expired waiver \(.id) (expired \(.expires))"' "${WAIVERS}" >&2
  cp "${WAIVERS}" "${WFILE}"
else
  echo "NOTE: no waiver file - gating on raw findings"
  echo '{"waivers":[]}' > "${WFILE}"
fi
mkdir -p "${VERDICTS}"

gate() {
  local item="$1" report="$2" verdict="${VERDICTS}/$1.txt"
  if [ -z "${GATE}" ]; then
    echo "SKIP ${item} 0" > "${verdict}"
    return 0
  fi
  if ! jq -e '(.SchemaVersion == 2) and ((.Results // []) | type == "array")' "${report}" >/dev/null; then
    echo "ERROR: ${report} is not a Trivy schema-2 report - refusing to gate on it" >&2
    exit 1
  fi
  jq -r --arg gate "${GATE}" --arg today "${TODAY}" --slurpfile w "${WFILE}" '
    ([$w[0].waivers[]? | select(.expires >= $today)]) as $active
    | [.Results[]? | .Vulnerabilities[]?
        | select(.Severity as $s | ($gate | split(",")) | index($s))
        | . as $v
        | ($active[] | select(.id == $v.VulnerabilityID and ((.package // $v.PkgName) == $v.PkgName))) as $m
        | if (($m.severity // $v.Severity) == $v.Severity)
          then "WAIVED: \($v.VulnerabilityID) (\($v.PkgName), \($v.Severity)) until \($m.expires) - \($m.reason) [approved by \($m."approved-by")]"
          else "WARNING: waiver \($m.id) declares severity \($m.severity) but the finding is \($v.Severity); not applied" end
      ] | unique | .[]' "${report}"
  local count
  count=$(jq --arg gate "${GATE}" --arg today "${TODAY}" --slurpfile w "${WFILE}" '
    ([$w[0].waivers[]? | select(.expires >= $today)]) as $active
    | [.Results[]?
        | (.Vulnerabilities[]?
            | select(. as $v | [$active[] | select(.id == $v.VulnerabilityID
                and ((.package // $v.PkgName) == $v.PkgName)
                and ((.severity // $v.Severity) == $v.Severity))] | length == 0)),
          .Secrets[]?]
    | [.[] | select(.Severity as $s | ($gate | split(",")) | index($s))]
    | length' "${report}")
  case "${count}" in ''|*[!0-9]*) echo "ERROR: unexpected findings count '${count}'" >&2; exit 1 ;; esac
  if [ "${count}" -gt 0 ]; then
    echo "FAIL ${item} ${count}" > "${verdict}"
  else
    echo "PASS ${item} 0" > "${verdict}"
  fi
  cat "${verdict}"
}

install_trivy

# ---------------------------------------------------------------------------
# packages, one rootfs scan per arch (security-check-package)
# ---------------------------------------------------------------------------
for arch in x86_64 arm64; do
  ROOT="${WORK}/scan-root-${arch}"
  mkdir -p "${ROOT}"
  found=0
  for f in "${PKG_DIR}"/arangodb4e-*linux-"${VERSION}"_"${arch}".tar.gz; do
    [ -e "$f" ] || continue
    case "$(basename "$f")" in *object_files*) continue ;; esac
    found=1
    d="${ROOT}/$(basename "$f")"
    mkdir -p "$d"
    tar -xzf "$f" -C "$d"
  done
  if [ "${found}" = 0 ]; then
    echo "no ${arch} packages of ${VERSION} in ${PKG_DIR}, skipping"
    continue
  fi
  REPORT="${WORK}/tar-${arch}.json"
  echo "=== rootfs scan of the ${arch} packages"
  trivy rootfs "${ROOT}" --exit-code 0 --format json --output "${REPORT}" \
    --severity UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL --no-progress --timeout 15m \
    --list-all-pkgs=true --skip-files "**/pip/_vendor/bom.cdx.json" \
    --skip-db-update --skip-java-db-update "${DB_FLAGS[@]}"
  [ -s "${REPORT}" ] || { echo "ERROR: the ${arch} package scan produced no report" >&2; exit 1; }
  expect_targets "${REPORT}" "Node.js,usr/bin/arangodb,usr/sbin/rclone-arangodb" 1
  # one report per package: path-targeted Results plus the package's share of
  # the aggregated (pathless) language Results
  for d in "${ROOT}"/*/; do
    PKG="$(basename "${d%/}")"
    jq --arg p "${PKG}" '
      .ArtifactName = $p
      | .Results = ([.Results[]? | select(.Target == $p or (.Target | startswith($p + "/")))]
          + [.Results[]? | select((.Target | contains("/")) | not)
              | .Vulnerabilities = [.Vulnerabilities[]? | select((.PkgPath // "") | startswith($p + "/"))]
              | .Packages = [.Packages[]? | select((.FilePath // "") | startswith($p + "/"))]
              | .Secrets = []
              | select((.Vulnerabilities | length) + (.Packages | length) > 0)])' \
      "${REPORT}" > "${PKG_DIR}/${PKG}.trivy.json"
    render "${PKG_DIR}/${PKG}.trivy.json"
  done
  # split completeness: the per-package reports account for everything
  A=$(jq '[.Results[]? | (.Vulnerabilities[]?, .Secrets[]?)] | length' "${REPORT}")
  B=$(jq '[.Results[]?.Packages[]?] | length' "${REPORT}")
  C=$(cd "${ROOT}" && for d in */; do cat "${PKG_DIR}/${d%/}.trivy.json"; done | jq -s '[.[].Results[]? | (.Vulnerabilities[]?, .Secrets[]?)] | length')
  D=$(cd "${ROOT}" && for d in */; do cat "${PKG_DIR}/${d%/}.trivy.json"; done | jq -s '[.[].Results[]?.Packages[]?] | length')
  if [ "${A}" != "${C}" ] || [ "${B}" != "${D}" ]; then
    echo "ERROR: per-package split lost or duplicated content: findings ${C}/${A}, inventory ${D}/${B}" >&2
    exit 1
  fi
  gate "tar-${arch}" "${REPORT}"
done

# ---------------------------------------------------------------------------
# images, one scan per image and arch (security-check-docker-image)
# ---------------------------------------------------------------------------
mkdir -p "${DOCKER_DIR}"
for image in ${IMAGES}; do
  case "${image}" in
    core|core-fips) EXPECT="usr/bin/arangodb,usr/sbin/rclone-arangodb"; MIN=3 ;;
    client-tools)   EXPECT="Node.js"; MIN=2 ;;
    *) echo "ERROR: unknown image ${image}" >&2; exit 1 ;;
  esac
  for arch in ${IMAGE_ARCHES}; do
    case "${arch}" in amd64) PLATFORM=linux/amd64 ;; arm64v8) PLATFORM=linux/arm64 ;; esac
    SCANNED="${IMAGE_REPO}${image}-preview:${DOCKER_TAG}-${arch}"
    PUBLISHED="arangodb/${image}:${DOCKER_TAG}"
    NAME="arangodb_${image}_${DOCKER_TAG}-${arch}"
    REPORT="${WORK}/${NAME}.json"
    echo "=== image scan of ${SCANNED} (${PLATFORM})"
    set +e
    trivy image "${SCANNED}" --platform "${PLATFORM}" --exit-on-eol 6 --exit-code 0 \
      --format json --output "${REPORT}" --severity UNKNOWN,LOW,MEDIUM,HIGH,CRITICAL \
      --no-progress --timeout 15m --list-all-pkgs=true --skip-files "**/pip/_vendor/bom.cdx.json" \
      --skip-db-update --skip-java-db-update "${DB_FLAGS[@]}"
    rc=$?
    set -e
    if [ "${rc}" = 6 ]; then
      echo "ERROR: the base OS of ${SCANNED} has reached end of life" >&2
      exit 1
    fi
    [ "${rc}" = 0 ] && [ -s "${REPORT}" ] || { echo "ERROR: scan of ${SCANNED} failed (exit ${rc})" >&2; exit 1; }
    expect_targets "${REPORT}" "${EXPECT}" "${MIN}"
    # published files name the image as it is published, not the -preview tag
    jq --arg ref "${PUBLISHED}" '
      .ArtifactName as $old
      | .ArtifactName = $ref | .Metadata.RepoTags = [$ref] | .Metadata.Reference = $ref | .Metadata.RepoDigests = []
      | .Results = [(.Results // [])[] | .Target |= (if startswith($old) then $ref + .[($old | length):] else . end)]' \
      "${REPORT}" > "${DOCKER_DIR}/${NAME}.trivy.json"
    render "${DOCKER_DIR}/${NAME}.trivy.json"
    gate "docker-${image}-${arch}" "${REPORT}"
  done
done

if [ "${STAGE_FAILED}" != 0 ]; then
  echo "ERROR: one or more reports/SBOMs could not be written (see above)" >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# summary next to the packages (like the nightly's arangodb4e-<VERSION>.txt)
# ---------------------------------------------------------------------------
{
  echo "ArangoDB ${VERSION} release packages and security checks"
  echo "========================================================="
  echo "Scanned:   $(date -u '+%Y-%m-%d %H:%M:%S UTC'), Trivy ${TRIVY_VERSION}, DB $(jq -r '.VulnerabilityDB.UpdatedAt // "?"' "${WORK}/trivy-version.json")"
  echo "Gate:      unwaived findings at or above ${FAIL_LEVEL}"
  sed 's/^/  /' "${VERDICTS}"/*.txt
  echo
  printf '  %-84s %9s  %s\n' "FILE" "SIZE (MB)" "SHA256"
  for f in "${PKG_DIR}"/arangodb4e-*"${VERSION}"_*.tar.gz; do
    [ -e "$f" ] || continue
    printf '  %-84s %9s  %s\n' "$(basename "$f")" "$(awk -v b="$(stat -c%s "$f")" 'BEGIN{printf "%.1f", b/1048576}')" "$(sha256sum "$f" | cut -d' ' -f1)"
  done
} > "${PKG_DIR}/arangodb4e-${VERSION}.txt"
cat "${PKG_DIR}/arangodb4e-${VERSION}.txt"

if grep -q '^FAIL ' "${VERDICTS}"/*.txt 2>/dev/null; then
  echo "ERROR: unwaived findings at or above ${FAIL_LEVEL} (see the reports). Fix the dependency or add a time-boxed, signed-off waiver to .circleci/trivy-gate-waivers.json, then rerun." >&2
  exit 1
fi
echo "security checks passed"

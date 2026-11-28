#!/usr/bin/env fish
source jenkins/helper/jenkins.fish 

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end

if test -z "$PANTHEON_SITE" -o "$PANTHEON_SITE" != "dev" -a "$PANTHEON_SITE" != "live"
  echo "`dev` or `live` pantheon.io should be chosen!"
  exit 1
end

if test "$RELEASE_TYPE" = "preview" -a "$RELEASE_IS_HEAD" = "true"
  echo "building a preview release can't be head"
  exit 1
end

if test "$RELEASE_TYPE" != "preview" -a "$RELEASE_IS_HEAD" != "true"
  echo "building an older release, updating only Enterprise snippets"
end

cleanPrepareLockUpdateClear
and cleanWorkspace
and switchBranches "$RELEASE_TAG" "$RELEASE_TAG" true
and findArangoDBVersion
or begin unlockDirectory ; exit 1 ; end

set META kmajv4agbby8qytdoqnqxeb904vbd5zk1mpq.arangodb.com

rm -f /tmp/index.html
echo "<html><body></body></html>" > /tmp/index.html

function uploadMeta
  cd /mnt/buildfiles/stage2
  and gsutil cp $ARANGODB_PACKAGES/snippets/Enterprise/meta.json gs://$META/wpv0cu548xhrw6h5carxr7s0rt8an71388mvx05znw/meta-enterprise-$ARANGODB_PACKAGES.json
  and gsutil cp /tmp/index.html gs://$META/index.html
end

# the arango.ai/downloads feed (download-hub-v2.json): add this release (or
# preview) from the same meta.json plus what only stage2 knows (debug symbols
# TAR.GZ, .asc/SBOM presence); the source's scripts/packaging/download-hub.py
# writes with if-generation-match and keeps exactly one .backup
function updateDownloadHub
  set -l tool $WORKDIR/work/ArangoDB/scripts/packaging/download-hub.py
  if not test -f $tool
    echo "FATAL: $RELEASE_TAG has no scripts/packaging/download-hub.py, download hub not updated"
    return 1
  end
  # 502 moves the images in parallel, so the FIPS image may still be -preview
  set -l fips no
  if "$DOCKER" manifest inspect arangodb/core-fips:$DOCKER_TAG > /dev/null 2>&1
    or "$DOCKER" manifest inspect arangodb/core-fips-preview:$DOCKER_TAG > /dev/null 2>&1
    set fips yes
  end
  set -l community
  if test -f /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Community/meta.json
    set community --source-meta /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Community/meta.json
  end
  echo "updating the download hub feed (FIPS image: $fips)"
  python3 $tool release \
    --hub gs://$META/wpv0cu548xhrw6h5carxr7s0rt8an71388mvx05znw/download-hub-v2.json \
    --meta /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Enterprise/meta.json $community \
    --pkg-dir /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/packages/Enterprise/Linux \
    --fips $fips
end

# there might be internet hickups
uploadMeta
and updateDownloadHub

set -l s $status
unlockDirectory
exit $s

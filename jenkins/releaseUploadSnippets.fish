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
  and if test "$ARANGODB_VERSION_MAJOR" -eq 3
        if test "$ARANGODB_VERSION_MINOR" -le 11; or begin; test "$ARANGODB_VERSION_MINOR" -eq 12; and test "$ARANGODB_VERSION_PATCH" -lt 5; end
          gsutil cp $ARANGODB_PACKAGES/snippets/Community/meta.json gs://$META/wpv0cu548xhrw6h5carxr7s0rt8an71388mvx05znw/meta-community-$ARANGODB_PACKAGES.json
        end
      end
  and gsutil cp $ARANGODB_PACKAGES/snippets/Enterprise/meta.json gs://$META/wpv0cu548xhrw6h5carxr7s0rt8an71388mvx05znw/meta-enterprise-$ARANGODB_PACKAGES.json
  and gsutil cp /tmp/index.html gs://$META/index.html
end

# the arango.ai/downloads feed (download-hub-v2.json), 3.12+: add this release
# (or preview) from the same meta.json; the release tag's own
# scripts/packaging/download-hub.py writes with if-generation-match and keeps
# exactly one .backup (tags without it are skipped with a warning)
function updateDownloadHub
  if test "$ARANGODB_VERSION_MAJOR" -eq 3; and test "$ARANGODB_VERSION_MINOR" -lt 12
    return 0
  end
  set -l tool $WORKDIR/work/ArangoDB/scripts/packaging/download-hub.py
  if not test -f $tool
    echo "WARNING: $RELEASE_TAG has no scripts/packaging/download-hub.py, download hub not updated"
    return 0
  end
  set -l deb no
  if "$DOCKER" manifest inspect arangodb/enterprise:$DOCKER_TAG-deb > /dev/null 2>&1
    or "$DOCKER" manifest inspect arangodb/enterprise-preview:$DOCKER_TAG-deb > /dev/null 2>&1
    set deb yes
  end
  set -l community
  if test -f /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Community/meta.json
    set community --source-meta /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Community/meta.json
  end
  # the tool prefers gcloud whenever it is installed, but gcloud ignores
  # ~/.boto: without an active gcloud account hide it, so gsutil is used
  set -l python python3
  set -l account (gcloud auth list --filter=status:ACTIVE --format="value(account)" 2>/dev/null)
  if command -q gcloud
    and test -z "$account"
    set python python3 -c 'import runpy, shutil, sys; w = shutil.which; shutil.which = lambda c, *a, **k: None if c == "gcloud" else w(c, *a, **k); sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name="__main__")'
  end
  echo "updating the download hub feed (Debian based image: $deb)"
  $python $tool release \
    --hub gs://$META/wpv0cu548xhrw6h5carxr7s0rt8an71388mvx05znw/download-hub-v2.json \
    --meta /mnt/buildfiles/stage2/$ARANGODB_PACKAGES/snippets/Enterprise/meta.json $community \
    --fips no --deb-image $deb
end

# there might be internet hickups
uploadMeta
and updateDownloadHub

set -l s $status
unlockDirectory
exit $s

#!/usr/bin/env fish
source jenkins/helper/jenkins.fish

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end

# Images: arangodb/core, arangodb/client-tools and (if built) arangodb/core-fips.
# stable:  arangodb/<repo>-preview:<tag> is copied to arangodb/<repo>:<tag>,
#          :<major>.<minor> and (RELEASE_IS_HEAD) :<major> and :latest
# preview: (alpha, beta, rc) arangodb/<repo>-preview:<tag> is moved to
#          arangodb/<repo>:<tag>: copied, then the preview tags are removed;
#          :<major>, :<major>.<minor>, :<major>.<minor>.<patch> and :latest
#          are left alone
if test "$RELEASE_TYPE" = "stable"
  echo "publishing a stable version, updating docker hub"
else if test "$RELEASE_TYPE" = "preview"
  echo "publishing a preview, moving its images from the -preview repositories"
else
  echo "unknown RELEASE_TYPE '$RELEASE_TYPE'"
  exit 1
end

set REGCTL_PATH "/tmp/regctl-linux-amd64"

function downloadLatestRegctl
  set -l meta (curl -s -L "https://api.github.com/repos/regclient/regclient/releases/latest")
  or begin ; echo "Finding download asset failed for latest regctl" ; exit 1 ; end
  set REGCTL_VER (echo $meta | jq -r ".name")
  or begin ; echo "Could not parse downloaded JSON" ; exit 1 ; end
  rm -rf /tmp/regctl-linux-amd64
  curl -s -L -o "$REGCTL_PATH" "https://github.com/regclient/regclient/releases/download/$REGCTL_VER/regctl-linux-amd64"
  and chmod 755 "$REGCTL_PATH"
  or begin ; echo "Failed to download regctl $REGCTL_VER" ; exit 1 ; end
end

function movePreview
  set -l to $argv[1]
  set -l from $to-preview
  set -l tag $argv[2]

  echo "Moving arangodb/$from:$tag to arangodb/$to:$tag"
  eval "$REGCTL_PATH image copy arangodb/$from:$tag arangodb/$to:$tag"
  and if test "$GCR_REG" = "On"
        eval "$REGCTL_PATH image copy arangodb/$to:$tag $GCR_REG_PREFIX""arangodb/$to:$tag"
      end
  or return 1

  # the copies exist, now drop the preview tags
  eval "$REGCTL_PATH tag delete arangodb/$from:$tag"
  or begin ; echo "FAILED to remove arangodb/$from:$tag, remove it manually" ; return 1 ; end
  if test "$GCR_REG" = "On"
    eval "$REGCTL_PATH tag delete $GCR_REG_PREFIX""arangodb/$from:$tag"
    or begin ; echo "FAILED to remove $GCR_REG_PREFIX""arangodb/$from:$tag, remove it manually" ; return 1 ; end
  end

  # and the per-architecture tags the release build pushed for the manifest
  for archSuffix in -amd64 -arm64v8
    for prefix in "" $GCR_REG_PREFIX
      if test -n "$prefix"; and test "$GCR_REG" != "On"
        continue
      end
      eval "$REGCTL_PATH tag delete $prefix""arangodb/$from:$tag$archSuffix"
      or echo "warning: could not remove $prefix""arangodb/$from:$tag$archSuffix"
    end
  end
  return 0
end

function updateDockerHub
  set -l to $argv[1]
  set -l from $to-preview
  set -l tag $argv[2]

  if test "$RELEASE_TYPE" = "preview"
    movePreview $to $tag
    return $status
  end

  set -l REGCTL_COPY "$REGCTL_PATH image copy"
  echo "Copying $from to $to"

  eval "$REGCTL_COPY arangodb/$from:$tag arangodb/$to:$tag"
  and eval "$REGCTL_COPY arangodb/$from:$tag arangodb/$to:$ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR"
  and if test "$RELEASE_IS_HEAD" = "true"
        eval "$REGCTL_COPY arangodb/$from:$tag arangodb/$to:$ARANGODB_VERSION_MAJOR"
        and eval "$REGCTL_COPY arangodb/$from:$tag arangodb/$to:latest"
      end
  and if test "$GCR_REG" = "On"
        eval "$REGCTL_COPY arangodb/$to:$tag $GCR_REG_PREFIX""arangodb/$to:$tag"
        and eval "$REGCTL_COPY arangodb/$to:$ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR $GCR_REG_PREFIX""arangodb/$to:$ARANGODB_VERSION_MAJOR.$ARANGODB_VERSION_MINOR"
        and if test "$RELEASE_IS_HEAD" = "true"
              eval "$REGCTL_COPY arangodb/$to:$ARANGODB_VERSION_MAJOR $GCR_REG_PREFIX""arangodb/$to:$ARANGODB_VERSION_MAJOR"
              and eval "$REGCTL_COPY arangodb/$to:latest $GCR_REG_PREFIX""arangodb/$to:latest"
            end
      end
end

cleanPrepareLockUpdateClear
and cleanWorkspace
and switchBranches "$RELEASE_TAG" "$RELEASE_TAG" true
and findArangoDBVersion
and downloadLatestRegctl
or begin ; unlockDirectory ; exit 1 ; end

# a pre-release is always published as preview: only its own tag, never
# :<major>, :<major>.<minor>, :<major>.<minor>.<patch> or :latest
switch "$ARANGODB_VERSION_RELEASE_TYPE"
  case alpha beta milestone preview rc
    if test "$RELEASE_TYPE" != "preview"
      echo "$ARANGODB_VERSION is a pre-release, publishing it as preview (RELEASE_TYPE was '$RELEASE_TYPE')"
      set -g RELEASE_TYPE preview
    end
end

set -l s 0
if test "$UPDATE_ENTERPRISE" = "true"
  for repo in core client-tools core-fips
    if test $repo = core-fips
      if not eval "$REGCTL_PATH manifest head arangodb/$repo-preview:$DOCKER_TAG" > /dev/null 2>&1
        echo "no arangodb/$repo-preview:$DOCKER_TAG (built without FIPS), skipping it"
        continue
      end
    end
    updateDockerHub $repo $DOCKER_TAG
    or set s 1
  end
else
  echo "UPDATE_ENTERPRISE is not true, nothing to do"
end

unlockDirectory
exit $s

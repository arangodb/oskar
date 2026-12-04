#!/usr/bin/env fish
source jenkins/helper/jenkins.fish

# Customer hotfix releases are not published on Docker Hub. Build the
# Enterprise images of this architecture the way the release does, from the
# build files of arangodb-ANY-build-linux copied into the workspace, and
# export them with docker save to stage1. Nothing is pushed anywhere, and
# the grype CVE report never fails the export.

if test -z "$RELEASE_TAG"
  echo "RELEASE_TAG required"
  exit 1
end

set -g distros alpine ubi deb
if test -n "$DOCKER_DISTROS"
  set distros (string split -n ' ' -- "$DOCKER_DISTROS")
end
for d in $distros
  if not contains -- $d alpine ubi deb
    echo "unknown distro '$d' in DOCKER_DISTROS"
    exit 1
  end
end

switch (uname -m)
  case x86_64
    set -g archSuffix "-amd64"
  case aarch64 arm64
    set -g archSuffix "-arm64v8"
  case '*'
    echo "fatal, unknown architecture "(uname -m)" for docker"
    exit 1
end

set -g exportTag (string replace -r '^v' '' -- "$RELEASE_TAG")
set -g exportDir /mnt/buildfiles/stage1/$RELEASE_TAG/release/packages/Enterprise/docker

function exportDockerImage
  set -l tag $exportTag
  test "$DOCKER_DISTRO" != "alpine"; and set tag "$tag-$DOCKER_DISTRO"
  set tag "$tag$archSuffix"
  set -l image arangodb/enterprise:$tag
  set -l file arangodb_enterprise_$tag.tar.gz

  echo "building $image for $exportDir/$file"
  buildDockerImage $image
  and validateDockerImageIfNeeded $image
  and begin
    "$DOCKER" save $DOCKER_URL_PREFIX$image | gzip > $WORKDIR/work/$file
    and test $pipestatus[1] -eq 0
  end
  and cp $WORKDIR/work/$file $exportDir/$file.tmp
  and mv -f $exportDir/$file.tmp $exportDir/$file
  set -l s $status

  rm -f $WORKDIR/work/$file $exportDir/$file.tmp
  "$DOCKER" rmi $DOCKER_URL_PREFIX$image > /dev/null 2>&1
  test $s -eq 0; or echo "export of $image failed"
  return $s
end

cleanPrepareLockUpdateClear
and cleanWorkspace
and switchBranches $RELEASE_TAG $RELEASE_TAG true
and unpackBuildFilesOn
and packBuildFilesOff
and moveResultsFromWorkspace
and enterprise
and gcrRegOff
and set -xg RELEASE_TYPE "stable"
and set -xg RELEASE_IS_HEAD "false"
and if test (findMinimalDebugInfo) = "On"
      packageStripExceptArangod
      minimalDebugInfoOn
    else
      packageStripAll
      minimalDebugInfoOff
    end
and sanOff
and maintainerOff
and releaseMode
and set -xg NOSTRIP 1
and enableDockerCveCheck
and enableCveReport
and set -xg PUBLISH_DOCKER_IMAGE_ONLY_IF_CVE_CHECKS_PASS Off
and buildStaticArangoDB
and downloadStarter
and downloadSyncer
and downloadRclone
and umask 000
and mkdir -p $exportDir
and begin
      set -l failed 0
      for d in $distros
        set -xg DOCKER_DISTRO $d
        exportDockerImage; or set failed 1
      end
      test $failed -eq 0
    end
and ls -l $exportDir

set -l s $status
cd "$HOME/$NODE_NAME/$OSKAR" ; moveResultsToWorkspace ; unlockDirectory
exit $s
